-- ============================================================
-- msdf_dotprod_ctrl_r2_v1.vhd
--
-- Dot-product engine around msdf_mac_r2_v1 (Phase 1.5):
--   result = sum_{i=0..K_G-1} x[i] * w[i]   (fixed-point)
--   optional: + bias, optional: ReLU
--
-- Memory model (TB-friendly):
--   - internal mem_x/mem_w arrays
--   - loaded through cfg write ports from testbench
--
-- Later upgrade:
--   - replace cfg ports with BRAM/AXI-stream, keep FSM same.
-- ============================================================

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

entity msdf_dotprod_ctrl_r2_v1 is
  generic (
    K_G              : natural := 64;  -- vector length
    OUT_DIGITS_G     : integer := 24;
    FIFO_DEPTH_G     : integer := 32;
    RECON_CA_BITS_G  : integer := 28;
    ACC_EXTRA_BITS_G : integer := 16;
    SATURATE_G       : boolean := true
  );
  port (
    clk   : in  std_logic;
    rst_n : in  std_logic;
    ce    : in  std_logic;

    -- dot-product control
    dp_start : in  std_logic;
    dp_ready : out std_logic;
    dp_busy  : out std_logic;

    -- optional post-processing
    bias_en  : in  std_logic := '0';
    bias_in  : in  signed(W_TOTAL_BITS+ACC_EXTRA_BITS_G-1 downto 0) := (others => '0');
    relu_en  : in  std_logic := '0';

    -- result
    result_out   : out signed(W_TOTAL_BITS+ACC_EXTRA_BITS_G-1 downto 0);
    result_valid : out std_logic;
    overflow_flag: out std_logic;

    -- TB/config write ports for x vector
    cfg_x_we   : in  std_logic := '0';
    cfg_x_addr : in  unsigned(15 downto 0) := (others => '0');  -- only low bits used
    cfg_x_data : in  w_fixed_t := W_ZERO;

    -- TB/config write ports for w vector
    cfg_w_we   : in  std_logic := '0';
    cfg_w_addr : in  unsigned(15 downto 0) := (others => '0');  -- only low bits used
    cfg_w_data : in  w_fixed_t := W_ZERO
  );
end entity;

architecture rtl of msdf_dotprod_ctrl_r2_v1 is

  constant ACC_TOTAL_BITS_C : integer := W_TOTAL_BITS + ACC_EXTRA_BITS_G;

  type mem_t is array (0 to K_G-1) of w_fixed_t;
  signal mem_x : mem_t := (others => W_ZERO);
  signal mem_w : mem_t := (others => W_ZERO);

  type state_t is (S_IDLE, S_CLEAR, S_LOAD, S_ISSUE, S_WAIT, S_DONE);
  signal st : state_t := S_IDLE;

  signal idx : natural range 0 to K_G-1 := 0;

  -- mac ports
  signal mac_start     : std_logic := '0';
  signal mac_acc_clear : std_logic := '0';

  signal mac_ready : std_logic;
  signal mac_busy  : std_logic;

  signal mac_acc_out   : signed(ACC_TOTAL_BITS_C-1 downto 0);
  signal mac_acc_valid : std_logic;
  signal mac_ovf       : std_logic;

  signal x_reg : w_fixed_t := W_ZERO;
  signal y_reg : w_fixed_t := W_ZERO;

  signal result_r       : signed(ACC_TOTAL_BITS_C-1 downto 0) := (others => '0');
  signal result_valid_r : std_logic := '0';
  signal ovf_r          : std_logic := '0';

  -- saturating add for post-bias (reuse logic here)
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
      maxv := (others => '1'); maxv(ACC_TOTAL_BITS_C-1) := '0';
      minv := (others => '0'); minv(ACC_TOTAL_BITS_C-1) := '1';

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

  -- instantiate MAC v1
  u_mac : entity work.msdf_mac_r2_v1
    generic map (
      OUT_DIGITS_G     => OUT_DIGITS_G,
      FIFO_DEPTH_G     => FIFO_DEPTH_G,
      RECON_CA_BITS_G  => RECON_CA_BITS_G,
      ACC_EXTRA_BITS_G => ACC_EXTRA_BITS_G,
      SATURATE_G       => SATURATE_G
    )
    port map (
      clk   => clk,
      rst_n => rst_n,
      ce    => ce,

      start     => mac_start,
      acc_clear => mac_acc_clear,
      acc_load  => '0',
      acc_in    => (others => '0'),

      x_in => x_reg,
      y_in => y_reg,

      ready => mac_ready,
      busy  => mac_busy,

      acc_out       => mac_acc_out,
      acc_valid     => mac_acc_valid,
      overflow_flag => mac_ovf
    );

  dp_ready <= '1' when st = S_IDLE else '0';
  dp_busy  <= '0' when st = S_IDLE else '1';

  result_out    <= result_r;
  result_valid  <= result_valid_r;
  overflow_flag <= ovf_r;

  process(clk)
    variable xi : integer;
    variable wi : integer;

    variable tmp_sum : signed(ACC_TOTAL_BITS_C-1 downto 0);
    variable ov_bias : std_logic;
  begin
    if rising_edge(clk) then
      if rst_n = '0' then
        st <= S_IDLE;
        idx <= 0;

        x_reg <= W_ZERO;
        y_reg <= W_ZERO;

        mac_start <= '0';
        mac_acc_clear <= '0';

        result_r <= (others => '0');
        result_valid_r <= '0';
        ovf_r <= '0';

      else
        -- default pulses low
        mac_start <= '0';
        mac_acc_clear <= '0';
        result_valid_r <= '0';

        if ce = '1' then

          -- TB/config writes into internal memory
          if cfg_x_we = '1' then
            xi := to_integer(cfg_x_addr);
            if (xi >= 0) and (xi < integer(K_G)) then
              mem_x(xi) <= cfg_x_data;
            end if;
          end if;

          if cfg_w_we = '1' then
            wi := to_integer(cfg_w_addr);
            if (wi >= 0) and (wi < integer(K_G)) then
              mem_w(wi) <= cfg_w_data;
            end if;
          end if;

          case st is

            when S_IDLE =>
              ovf_r <= '0';
              if dp_start = '1' then
                idx <= 0;
                mac_acc_clear <= '1';   -- clear MAC accumulator
                st <= S_LOAD;
              end if;

            when S_LOAD =>
              -- load operands for idx
              x_reg <= mem_x(idx);
              y_reg <= mem_w(idx);
              st <= S_ISSUE;

            when S_ISSUE =>
              -- wait until MAC is ready, then pulse start
              if mac_ready = '1' then
                mac_start <= '1';
                st <= S_WAIT;
              end if;

            when S_WAIT =>
              -- wait for MAC to produce one accumulation update
              if mac_acc_valid = '1' then
                if mac_ovf = '1' then
                  ovf_r <= '1';
                end if;

                if idx = K_G-1 then
                  st <= S_DONE;
                else
                  idx <= idx + 1;
                  st <= S_LOAD;
                end if;
              end if;

            when S_DONE =>
              -- take final MAC accumulator and apply optional bias / relu
              tmp_sum := mac_acc_out;
              ov_bias := '0';

              if bias_en = '1' then
                sat_add_proc(tmp_sum, bias_in, SATURATE_G, tmp_sum, ov_bias);
                if ov_bias = '1' then
                  ovf_r <= '1';
                end if;
              end if;

              if relu_en = '1' then
                if tmp_sum(tmp_sum'high) = '1' then
                  tmp_sum := (others => '0');
                end if;
              end if;

              result_r <= tmp_sum;
              result_valid_r <= '1';
              st <= S_IDLE;

            when others =>
              st <= S_IDLE;

          end case;
        end if;
      end if;
    end if;
  end process;

end architecture;
