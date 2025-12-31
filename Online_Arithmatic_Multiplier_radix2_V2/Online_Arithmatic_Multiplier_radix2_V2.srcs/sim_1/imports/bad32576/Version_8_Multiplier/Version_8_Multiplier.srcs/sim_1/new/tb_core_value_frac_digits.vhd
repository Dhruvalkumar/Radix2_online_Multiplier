-- ============================================================================
-- Testbench 2: Core Numeric Value Check (Fractional MSDF Digit Streams)
--
-- Purpose
--   Validate end-to-end numeric correctness for simple fractional operands by:
--     - Driving MSDF fractional digits into the core (x_{j+4}, y_{j+4})
--     - Collecting the core’s output digit stream (p_digit_out, out_valid)
--     - Reconstructing the fixed-point product using msdf_mul_otfc_recon_r2
--     - Comparing against a fixed-point reference multiply (within tail bound)
--
-- What this specifically checks
--   - Correct multiplication for known fractional patterns (0.5, 0.75, 0.25, sign)
--   - Correct δ flush behavior: feed N_IN digits then δ zero digits
--   - Correct behavior under core CE stalls, while recon free-runs
--   - Robust digit transfer using a 1-entry buffer (prevents loss when stalls occur)
--
-- Pass criteria
--   Reconstructed output matches reference product within tail_bound_lsb(L),
--   and recon consumes exactly N_OUT digits (recon_cnt = N_OUT_DIGITS).
--
-- Notes
--   A time-0 warning about v_hat U/X may appear before reset. This TB validates
--   post-reset end-to-end correctness, which is the relevant condition.
-- ============================================================================



library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

entity tb_core_value_frac_digits is
end entity;


--- test bench 2
architecture tb of tb_core_value_frac_digits is

  constant CLK_PERIOD : time := 10 ns;

  constant N_IN_DIGITS_TB  : integer := 16;
  constant N_OUT_DIGITS_TB : integer := 16;
  constant DELTA_TB        : integer := ONLINE_DELAY_MUL; -- expected 3

  -- feed N_IN digits, then δ flush steps with zeros
  constant TOTAL_ACCEPT_STEPS : integer := N_IN_DIGITS_TB + DELTA_TB;

  constant MAX_CYCLES : integer := 200000;

  signal clk   : std_logic := '0';
  signal rst_n : std_logic := '0';

  -- CE that stalls ONLY the core stepping in this TB
  signal ce       : std_logic := '1';
  signal in_valid : std_logic := '0';

  signal x_digit_in  : sd_digit_t := SD_ZERO;
  signal y_digit_in  : sd_digit_t := SD_ZERO;

  signal p_digit_out : sd_digit_t := SD_ZERO;
  signal out_valid   : std_logic := '0';

  -- recon
  signal start_recon : std_logic := '0';
  signal recon_w     : w_fixed_t := (others => '0');
  signal recon_vld   : std_logic := '0';
  signal recon_cnt   : integer range 0 to N_OUT_DIGITS_TB := 0;

  -- recon free-run CE
  signal ce_recon : std_logic := '1';

  -- ================================================================
  -- CE-stall-safe 1-entry buffer between core and recon
  -- ================================================================
  signal p_buf_vld     : std_logic := '0';
  signal p_buf_dig     : sd_digit_t := SD_ZERO;
  signal recon_accept  : std_logic := '0';

  ---------------------------------------------------------------------------
  -- helpers
  ---------------------------------------------------------------------------
  function next_seed(s : integer) return integer is
  begin
    return (s * 17 + 5) mod 65521;
  end function;

  function abs_i(x : integer) return integer is
  begin
    if x < 0 then return -x; else return x; end if;
  end function;

  function ref_mul_fixed(xv : integer; yv : integer) return integer is
  begin
    -- both xv and yv are already scaled by W_SCALE
    return (xv * yv) / W_SCALE;
  end function;

  function tail_bound_lsb(L : integer) return integer is
    variable e : integer;
  begin
    e := W_FRAC_BITS - L;
    if e <= 0 then
      return 2;
    else
      return (2**e) + 2;
    end if;
  end function;

  -- Fractional MSDF digit generator:
  -- digit_idx = 0 -> 2^-1 -> bit (W_FRAC_BITS-1)
  -- digit_idx = 1 -> 2^-2 -> bit (W_FRAC_BITS-2)
  function frac_sd_digit(x_i : integer; digit_idx : integer) return sd_digit_t is
    variable mag    : integer;
    variable bitpos : integer;
    variable b      : integer;
    variable d      : sd_digit_t;
  begin
    if (digit_idx < 0) or (digit_idx >= N_IN_DIGITS_TB) then
      return SD_ZERO;
    end if;

    mag := abs_i(x_i);

    bitpos := (W_FRAC_BITS - 1) - digit_idx;  -- fractional bit position
    if bitpos < 0 then
      b := 0;
    else
      b := (mag / (2**bitpos)) mod 2;
    end if;

    if b = 1 then
      d := SD_POS1;
    else
      d := SD_ZERO;
    end if;

    if x_i < 0 then
      if d = SD_POS1 then
        return SD_NEG1;
      else
        return SD_ZERO;
      end if;
    else
      return d;
    end if;
  end function;

begin

  clk <= not clk after CLK_PERIOD/2;

  dut : entity work.new_msdf_core_seq_r2
    port map (
      clk         => clk,
      rst_n       => rst_n,
      ce          => ce,        -- core stalled by ce
      x_digit_in  => x_digit_in,
      y_digit_in  => y_digit_in,
      in_valid    => in_valid,
      p_digit_out => p_digit_out,
      out_valid   => out_valid
    );

  -- ================================================================
  -- Output buffer: POP then PUSH (push wins)
  -- Recon is free-running, so POP does NOT depend on ce
  -- ================================================================
  process(clk)
  begin
    if rising_edge(clk) then
      if (rst_n = '0') or (start_recon = '1') then
        p_buf_vld <= '0';
        p_buf_dig <= SD_ZERO;
      else
        -- POP first: if recon will accept this cycle
        if (p_buf_vld = '1') then
          p_buf_vld <= '0';
        end if;

        -- PUSH second: capture any core output pulse (wins if pop+push same cycle)
        if out_valid = '1' then
          p_buf_vld <= '1';
          p_buf_dig <= p_digit_out;
        end if;
      end if;
    end if;
  end process;

  recon_accept <= p_buf_vld;

  u_recon : entity work.msdf_mul_otfc_recon_r2
    generic map (
      CA_BITS    => 28,
      MAX_DIGITS => N_OUT_DIGITS_TB
    )
    port map (
      clk         => clk,
      rst_n       => rst_n,
      ce          => ce_recon,      -- ALWAYS '1'
      start       => start_recon,
      in_valid    => recon_accept,
      d_in        => p_buf_dig,
      recon_out   => recon_w,
      out_valid   => recon_vld,
      digit_count => recon_cnt
    );

  stim : process
    type mode_t is (NO_STALL, RAND_CE_STALL);

    variable seed      : integer := 19;
    variable cyc       : integer := 0;

    variable acc_steps : integer := 0; -- accepted steps: (ce=1 & in_valid=1)
    variable in_idx    : integer := 0; -- which input digit index we are feeding (0..N_IN-1)
    variable out_pulses: integer := 0;

    variable x_i       : integer;
    variable y_i       : integer;
    variable ref_i     : integer;
    variable out_i     : integer;
    variable bnd       : integer;

    variable ce_n      : std_logic;
    variable want_step : boolean;

    procedure tick_fall is
    begin
      wait until falling_edge(clk);
      wait for 0 ns;
    end procedure;

    procedure tick_rise is
    begin
      wait until rising_edge(clk);
      wait for 1 ns;
    end procedure;

    procedure do_reset is
    begin
      tick_fall;
      rst_n       <= '0';
      ce          <= '1';
      in_valid    <= '0';
      x_digit_in  <= SD_ZERO;
      y_digit_in  <= SD_ZERO;
      start_recon <= '0';

      tick_rise;
      tick_rise;

      tick_fall;
      rst_n <= '1';
      tick_rise;

      acc_steps  := 0;
      in_idx     := 0;
      out_pulses := 0;
      cyc        := 0;
    end procedure;

    procedure run_case(label_s : string; xv : integer; yv : integer; m : mode_t) is
    begin
      x_i   := xv;
      y_i   := yv;
      ref_i := ref_mul_fixed(x_i, y_i);

      do_reset;

      -- recon start pulse
      tick_fall;
      ce          <= '1';
      start_recon <= '1';
      tick_rise;
      tick_fall;
      start_recon <= '0';

      -- run until recon consumed N_OUT digits
      while recon_cnt < N_OUT_DIGITS_TB loop

        -- choose CE for next cycle (core stall only)
        if m = NO_STALL then
          ce_n := '1';
        else
          seed := next_seed(seed);
          if (seed mod 10) < 7 then
            ce_n := '1';
          else
            ce_n := '0';
          end if;
        end if;

        want_step := (ce_n = '1') and (acc_steps < TOTAL_ACCEPT_STEPS);

        -- next step inputs: feed real digits for first N_IN accepted steps, then flush zeros
        if in_idx < N_IN_DIGITS_TB then
          x_digit_in <= frac_sd_digit(x_i, in_idx);
          y_digit_in <= frac_sd_digit(y_i, in_idx);
        else
          x_digit_in <= SD_ZERO;
          y_digit_in <= SD_ZERO;
        end if;

        if want_step then
          in_valid <= '1';
        else
          in_valid <= '0';
        end if;

        ce <= ce_n;

        tick_rise;

        -- accepted step bookkeeping
        if (ce = '1') and (in_valid = '1') then
          acc_steps := acc_steps + 1;
          if in_idx < N_IN_DIGITS_TB then
            in_idx := in_idx + 1;
          end if;
        end if;

        if out_valid = '1' then
          out_pulses := out_pulses + 1;
          assert is_valid_sd_digit(p_digit_out)
            report "TB FAIL: illegal p_digit_out when out_valid=1 (" & label_s & ")"
            severity failure;
        end if;

        -- watchdog
        cyc := cyc + 1;
        if cyc > MAX_CYCLES then
          assert false
            report "TB FAIL: watchdog (" & label_s & ")" &
                   " acc_steps=" & integer'image(acc_steps) &
                   " in_idx=" & integer'image(in_idx) &
                   " out_pulses=" & integer'image(out_pulses) &
                   " recon_cnt=" & integer'image(recon_cnt) &
                   " p_buf_vld=" & std_logic'image(p_buf_vld) &
                   " ce=" & std_logic'image(ce)
            severity failure;
        end if;

      end loop;

      tick_rise;

      out_i := to_integer(recon_w);

      if abs_i(out_i - ref_i) > bnd then
        assert false
          report "TB FAIL: value mismatch (" & label_s & ") out=" & integer'image(out_i) &
                 " ref=" & integer'image(ref_i) &
                 " bound=" & integer'image(bnd)
          severity failure;
      end if;

      report "PASS: " & label_s &
             " out=" & integer'image(out_i) &
             " ref=" & integer'image(ref_i) &
             " bound=" & integer'image(bnd) &
             " out_pulses=" & integer'image(out_pulses) &
             " recon_cnt=" & integer'image(recon_cnt)
        severity note;
    end procedure;

  begin
    bnd := tail_bound_lsb(N_OUT_DIGITS_TB);

    run_case("FRAC_NO_STALL_0p5x0p5",    (W_SCALE/2),   (W_SCALE/2),   NO_STALL);
    run_case("FRAC_NO_STALL_0p75x0p25",  (3*W_SCALE)/4, (W_SCALE/4),   NO_STALL);
    run_case("FRAC_NO_STALL_-0p5x0p5",   -(W_SCALE/2),  (W_SCALE/2),   NO_STALL);

    run_case("FRAC_CE_STALL_0p5x0p5",    (W_SCALE/2),   (W_SCALE/2),   RAND_CE_STALL);

    report "TB PASSED: core value tests using fractional manual digits OK" severity note;
    wait;
  end process;

end architecture;
