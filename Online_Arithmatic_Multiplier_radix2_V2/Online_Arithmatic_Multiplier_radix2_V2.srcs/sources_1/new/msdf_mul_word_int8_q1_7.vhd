library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

entity msdf_mul_word_int8_q1_7 is
  generic (
    N_DIGITS     : integer := 20; -- Step 1C
    OUT_DIGITS   : integer := 12;
    GUARD_DIGITS : integer := 2
  );
  port (
    clk   : in  std_logic;
    rst_n : in  std_logic; -- active-low (works with async or sync inside submodules)
    ce    : in  std_logic;

    start : in  std_logic;
    x8    : in  signed(7 downto 0);  -- Q1.7
    w8    : in  signed(7 downto 0);  -- Q1.7

    done : out std_logic;            -- 1-cycle pulse
    busy : out std_logic;
    prod : out w_fixed_t
  );
end entity;

architecture rtl of msdf_mul_word_int8_q1_7 is

  constant Q_FRAC_BITS     : integer := 7;
  constant SHIFT_Q7_TO_W   : integer := W_FRAC_BITS - Q_FRAC_BITS; -- 12-7=5

  constant MAX_OUT_DIGITS  : integer := N_DIGITS - ONLINE_DELAY_MUL;

  function imin(a,b : integer) return integer is
  begin
    if a < b then return a; else return b; end if;
  end function;

  function imax(a,b : integer) return integer is
  begin
    if a > b then return a; else return b; end if;
  end function;

  constant GUARD_EFF      : integer := imax(0, imin(GUARD_DIGITS, MAX_OUT_DIGITS - OUT_DIGITS));
  constant TARGET_DIGITS  : integer := OUT_DIGITS + GUARD_EFF;

  -- local reset per operation (active-low)
  signal op_reset_pulse : std_logic := '0';
  signal local_rst_n    : std_logic := '0';

  -- one-time clamp warning flag
  signal guard_warned   : std_logic := '0';

  -- latched/scaled operands
  signal x_fixed : w_fixed_t := (others => '0');
  signal w_fixed : w_fixed_t := (others => '0');

  -- stream control
  signal x_start : std_logic := '0';
  signal w_start : std_logic := '0';
  signal adv     : std_logic := '0';

  -- stream outputs
  signal x_digit : sd_digit_t := SD_ZERO;
  signal w_digit : sd_digit_t := SD_ZERO;
  signal x_vld   : std_logic  := '0';
  signal w_vld   : std_logic  := '0';

  -- core interface
  signal in_valid_s     : std_logic := '0';
  signal core_out_digit : sd_digit_t := SD_ZERO;
  signal core_out_vld   : std_logic := '0';

  -- recon
  signal recon_start : std_logic := '0';
  signal recon_val   : w_fixed_t := (others => '0');
  signal recon_vld   : std_logic := '0';
  signal digit_count : integer range 0 to 256 := 0;

  -- outputs
  signal prod_r : w_fixed_t := (others => '0');
  signal done_r : std_logic := '0';
  signal busy_r : std_logic := '0';

  type state_t is (IDLE, PULSE_RESET, KICKOFF, RUN_FEED, WAIT_RECON, FINISH);
  signal st : state_t := IDLE;

  signal feed_cnt : integer range 0 to N_DIGITS := 0;

begin

  prod <= prod_r;
  done <= done_r;
  busy <= busy_r;

  -- Make expression legal for strict tools
  in_valid_s <= x_vld and w_vld;

  -- local reset: also held low during global reset
  local_rst_n <= '0' when (rst_n = '0') or (op_reset_pulse = '1') else '1';

  --------------------------------------------------------------------------
  -- Stream generators
  --------------------------------------------------------------------------
  u_x_stream : entity work.sfix_to_msdf2_stream_r2
    generic map ( N_DIGITS => N_DIGITS )
    port map (
      clk       => clk,
      rst_n     => local_rst_n,
      ce        => ce,
      start     => x_start,
      advance   => adv,
      x_in      => x_fixed,
      digit_out => x_digit,
      valid     => x_vld,
      done      => open,
      busy      => open
    );

  u_w_stream : entity work.sfix_to_msdf2_stream_r2
    generic map ( N_DIGITS => N_DIGITS )
    port map (
      clk       => clk,
      rst_n     => local_rst_n,
      ce        => ce,
      start     => w_start,
      advance   => adv,
      x_in      => w_fixed,
      digit_out => w_digit,
      valid     => w_vld,
      done      => open,
      busy      => open
    );

  --------------------------------------------------------------------------
  -- Multiplier core (no edits)
  --------------------------------------------------------------------------
  u_core : entity work.new_msdf_core_seq_r2_dbg_clean
    port map (
      clk         => clk,
      rst_n       => local_rst_n,
      ce          => ce,
      x_digit_in  => x_digit,
      y_digit_in  => w_digit,
      in_valid    => in_valid_s,

      p_digit_out => core_out_digit,
      out_valid   => core_out_vld,

      dbg_w_reg     => open,
      dbg_w_next    => open,
      dbg_h1_term   => open,
      dbg_v_term    => open,
      dbg_v_hat     => open,
      dbg_p_raw     => open,
      dbg_init_mode => open
    );

  --------------------------------------------------------------------------
  -- On-the-fly reconstructor
  --------------------------------------------------------------------------
  u_recon : entity work.msdf_mul_otfc_recon_r2
    generic map (
      CA_BITS    => 28,
      MAX_DIGITS => 256
    )
    port map (
      clk         => clk,
      rst_n       => local_rst_n,
      ce          => ce,
      start       => recon_start,
      in_valid    => core_out_vld,
      d_in        => core_out_digit,
      recon_out   => recon_val,
      out_valid   => recon_vld,
      digit_count => digit_count
    );

  --------------------------------------------------------------------------
  -- Control FSM
  --------------------------------------------------------------------------
  process(clk)
    variable x8_ext   : signed(W_TOTAL_BITS-1 downto 0);
    variable w8_ext   : signed(W_TOTAL_BITS-1 downto 0);
    variable x_scaled : signed(W_TOTAL_BITS-1 downto 0);
    variable w_scaled : signed(W_TOTAL_BITS-1 downto 0);
  begin
    if rising_edge(clk) then

      -- default pulses
      done_r         <= '0';
      x_start        <= '0';
      w_start        <= '0';
      recon_start    <= '0';
      adv            <= '0';
      op_reset_pulse <= '0';

      if rst_n = '0' then
        st           <= IDLE;
        busy_r       <= '0';
        prod_r       <= (others => '0');
        x_fixed      <= (others => '0');
        w_fixed      <= (others => '0');
        feed_cnt     <= 0;
        guard_warned <= '0';

      elsif ce = '1' then
        case st is

          when IDLE =>
            busy_r   <= '0';
            feed_cnt <= 0;

            if start = '1' then
              -- print clamp warning once (should not trigger with N=20 OUT=12 GUARD=2)
              if (guard_warned = '0') and (GUARD_DIGITS /= GUARD_EFF) then
                report "msdf_mul_word_int8_q1_7: GUARD_DIGITS clamped from "
                       & integer'image(GUARD_DIGITS) & " to " & integer'image(GUARD_EFF)
                       & " because max output digits = " & integer'image(MAX_OUT_DIGITS)
                       severity warning;
                guard_warned <= '1';
              end if;

              -- latch and scale Q1.7 -> 2^W_FRAC_BITS
              x8_ext   := resize(x8, W_TOTAL_BITS);
              w8_ext   := resize(w8, W_TOTAL_BITS);
              x_scaled := shift_left(x8_ext, SHIFT_Q7_TO_W);
              w_scaled := shift_left(w8_ext, SHIFT_Q7_TO_W);

              x_fixed  <= w_fixed_t(x_scaled);
              w_fixed  <= w_fixed_t(w_scaled);

              busy_r <= '1';
              st <= PULSE_RESET;
            end if;

          when PULSE_RESET =>
            -- Hold local reset low for a full clock cycle
            op_reset_pulse <= '1';
            st <= KICKOFF;

          when KICKOFF =>
            -- start streams + recon fresh
            x_start     <= '1';
            w_start     <= '1';
            recon_start <= '1';
            feed_cnt    <= 0;
            st          <= RUN_FEED;

          when RUN_FEED =>
            if feed_cnt < N_DIGITS then
              adv <= '1';
              feed_cnt <= feed_cnt + 1;
            else
              st <= WAIT_RECON;
            end if;

          when WAIT_RECON =>
            if (recon_vld = '1') and (digit_count = TARGET_DIGITS) then
              prod_r <= recon_val;
              st <= FINISH;
            end if;

          when FINISH =>
            done_r <= '1';
            busy_r <= '0';
            st <= IDLE;

          when others =>
            st <= IDLE;

        end case;
      end if;
    end if;
  end process;

end architecture;
