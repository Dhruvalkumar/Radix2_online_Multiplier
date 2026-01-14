-- ============================================================
-- msdf_mac_r2_v1.vhd
--
-- MSDF Radix-2 MAC (v1): recon-to-fixed accumulator
--
-- Key fix vs earlier version:
--   - w_start is COMBINATIONAL (no 1-cycle delay)
--     so wrapper samples x_in/y_in on the same clock edge
--     where start is accepted (start=1 & ready=1).
--
-- This makes the external contract clean and allows "start spam"
-- stress tests without operand mis-capture.
--
-- Acc behavior:
--   - On wrapper prod_valid: acc := acc + prod_out
--   - acc_valid pulses for 1 cycle per accumulation
--   - Saturating add optional (default true)
-- ============================================================

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

entity msdf_mac_r2_v1 is
  generic (
    OUT_DIGITS_G       : integer := 24;
    FIFO_DEPTH_G       : integer := 32;
    RECON_CA_BITS_G    : integer := 28;

    ACC_EXTRA_BITS_G   : integer := 16;   -- guard bits above W_TOTAL_BITS
    SATURATE_G         : boolean := true  -- true=saturate, false=wrap
  );
  port (
    clk   : in  std_logic;
    rst_n : in  std_logic;
    ce    : in  std_logic;

    start     : in  std_logic;
    acc_clear : in  std_logic;
    acc_load  : in  std_logic := '0';
    acc_in    : in  signed(W_TOTAL_BITS-1 downto 0) := (others => '0');

    x_in : in w_fixed_t;
    y_in : in w_fixed_t;

    ready : out std_logic;
    busy  : out std_logic;

    acc_out       : out signed(W_TOTAL_BITS+ACC_EXTRA_BITS_G-1 downto 0);
    acc_valid     : out std_logic;
    overflow_flag : out std_logic
  );
end entity;

architecture rtl of msdf_mac_r2_v1 is

  constant ACC_TOTAL_BITS_C : integer := W_TOTAL_BITS + ACC_EXTRA_BITS_G;

  -- wrapper signals
  signal w_ready : std_logic;
  signal w_busy  : std_logic;

  signal w_p_digit : sd_digit_t;
  signal w_p_valid : std_logic;
  signal w_p_ready : std_logic := '1';

  signal w_prod_out   : w_fixed_t;
  signal w_prod_valid : std_logic;

  -- COMBINATIONAL start into wrapper (fix)
  signal w_start : std_logic;

  -- accumulator regs
  signal acc_r       : signed(ACC_TOTAL_BITS_C-1 downto 0) := (others => '0');
  signal acc_valid_r : std_logic := '0';
  signal ovf_r       : std_logic := '0';

  function sext_to_acc(v : signed) return signed is
  begin
    return resize(v, ACC_TOTAL_BITS_C);
  end function;

  procedure sat_add_proc(
    a      : in  signed(ACC_TOTAL_BITS_C-1 downto 0);
    b      : in  signed(ACC_TOTAL_BITS_C-1 downto 0);
    sat_en : in  boolean;
    sum    : out signed(ACC_TOTAL_BITS_C-1 downto 0);
    ovf    : out std_logic
  ) is
    variable sum_ext : signed(ACC_TOTAL_BITS_C downto 0);
    variable s       : signed(ACC_TOTAL_BITS_C-1 downto 0);
    variable a_msb   : std_logic;
    variable b_msb   : std_logic;
    variable s_msb   : std_logic;
    variable ov      : std_logic := '0';
    variable maxv    : signed(ACC_TOTAL_BITS_C-1 downto 0);
    variable minv    : signed(ACC_TOTAL_BITS_C-1 downto 0);
  begin
    sum_ext := resize(a, ACC_TOTAL_BITS_C+1) + resize(b, ACC_TOTAL_BITS_C+1);
    s       := sum_ext(ACC_TOTAL_BITS_C-1 downto 0);

    a_msb := a(ACC_TOTAL_BITS_C-1);
    b_msb := b(ACC_TOTAL_BITS_C-1);
    s_msb := s(ACC_TOTAL_BITS_C-1);

    if (a_msb = b_msb) and (s_msb /= a_msb) then
      ov := '1';
    end if;

    if sat_en and (ov = '1') then
      maxv := (others => '1'); maxv(ACC_TOTAL_BITS_C-1) := '0'; -- 0111..1
      minv := (others => '0'); minv(ACC_TOTAL_BITS_C-1) := '1'; -- 1000..0

      if a_msb = '0' then
        sum := maxv;
      else
        sum := minv;
      end if;
      ovf := '1';
    else
      sum := s;
      ovf := ov;
    end if;
  end procedure;

begin

  -- clean top-level handshake: start accepted when (start=1 & ready=1) at a clock edge
  w_start <= '1' when (ce = '1') and (start = '1') and (w_ready = '1') else '0';

  u_mul_wrap : entity work.msdf_mul_wrapper_r2
    generic map (
      OUT_DIGITS_G    => OUT_DIGITS_G,
      FIFO_DEPTH_G    => FIFO_DEPTH_G,
      RECON_CA_BITS_G => RECON_CA_BITS_G
    )
    port map (
      clk   => clk,
      rst_n => rst_n,
      ce    => ce,

      start => w_start,
      x_in  => x_in,
      y_in  => y_in,

      ready => w_ready,
      busy  => w_busy,

      p_digit => w_p_digit,
      p_valid => w_p_valid,
      p_ready => w_p_ready,

      prod_out   => w_prod_out,
      prod_valid => w_prod_valid,

      dbg_w_reg     => open,
      dbg_w_next    => open,
      dbg_h1_term   => open,
      dbg_v_term    => open,
      dbg_v_hat     => open,
      dbg_p_raw     => open,
      dbg_init_mode => open,

      err_start_while_busy => open
    );

  ready <= w_ready;
  busy  <= w_busy;

  acc_out       <= acc_r;
  acc_valid     <= acc_valid_r;
  overflow_flag <= ovf_r;

  process(clk)
    variable ov_local : std_logic;
    variable prod_ext : signed(ACC_TOTAL_BITS_C-1 downto 0);
    variable acc_next : signed(ACC_TOTAL_BITS_C-1 downto 0);
  begin
    if rising_edge(clk) then
      if rst_n = '0' then
        acc_r       <= (others => '0');
        acc_valid_r <= '0';
        ovf_r       <= '0';
      else
        acc_valid_r <= '0';

        if ce = '1' then

          -- priority: clear/load overrides accumulation
          if acc_clear = '1' then
            acc_r <= (others => '0');
            ovf_r <= '0';

          elsif acc_load = '1' then
            acc_r <= resize(acc_in, ACC_TOTAL_BITS_C);
            ovf_r <= '0';

          elsif w_prod_valid = '1' then
            prod_ext := sext_to_acc(signed(w_prod_out));
            sat_add_proc(acc_r, prod_ext, SATURATE_G, acc_next, ov_local);

            acc_r <= acc_next;
            if ov_local = '1' then
              ovf_r <= '1';
            end if;

            acc_valid_r <= '1';
          end if;

        end if;
      end if;
    end if;
  end process;

end architecture;
