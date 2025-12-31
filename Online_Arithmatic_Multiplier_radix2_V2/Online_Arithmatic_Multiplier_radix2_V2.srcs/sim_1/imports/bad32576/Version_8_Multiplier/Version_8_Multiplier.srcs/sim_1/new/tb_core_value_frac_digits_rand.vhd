
-- ============================================================================
-- Testbench 3: Core Numeric Value Check (Fractional Digits, Directed + Random)
--
-- Purpose
--   Stress the end-to-end numeric correctness of the radix-2 MSDF online
--   multiplier core using fractional-only digit streams in [-1, 1), including
--   many random operand pairs and CE-stall conditions.
--
-- How it works
--   - Drives N_IN fractional MSDF digits into the core, then applies δ flush
--     accepted steps with zero digits (TOTAL_ACCEPT_STEPS = N_IN + δ).
--   - Buffers core output digits with a 1-entry FIFO (POP then PUSH; push wins)
--     so recon never misses a digit even when the core is stalled.
--   - Reconstructs the product using msdf_mul_otfc_recon_r2 (free-running CE).
--   - Compares reconstructed fixed-point result against a fixed-point reference
--     multiply within the expected truncation/tail bound (tail_bound_lsb).
--
-- What this specifically checks
--   - Correct numeric results for directed cases (incl. sign mix like 0.9 x -0.9)
--   - Random coverage: N_RAND_TESTS operand pairs per mode
--   - Correct behavior with NO_STALL and with randomized core CE stalls
--   - Output stream integrity: exactly N_OUT output digits (out_pulses=N_OUT)
--
-- Pass criteria
--   |recon_w - ref_mul_fixed(x,y)| <= tail_bound_lsb(N_OUT),
--   and out_pulses/recon_cnt both equal N_OUT_DIGITS.
--
-- Notes
--   A time-0 v_hat U/X warning may appear before reset; this TB validates the
--   post-reset functional behavior which is what matters.
-- ============================================================================




library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

entity tb_core_value_frac_digits_rand is
end entity;

--- test bench 3 

architecture tb of tb_core_value_frac_digits_rand is

  constant CLK_PERIOD : time := 10 ns;

  constant N_IN_DIGITS_TB  : integer := 16;
  constant N_OUT_DIGITS_TB : integer := 16;
  constant DELTA_TB        : integer := ONLINE_DELAY_MUL; -- expected 3

  -- feed N_IN digits, then δ flush accepted steps with zeros
  constant TOTAL_ACCEPT_STEPS : integer := N_IN_DIGITS_TB + DELTA_TB;

  constant MAX_CYCLES   : integer := 400000;
  constant N_RAND_TESTS : integer := 50;

  signal clk   : std_logic := '0';
  signal rst_n : std_logic := '0';

  -- core CE can stall, recon CE runs free
  signal core_ce  : std_logic := '1';
  signal recon_ce : std_logic := '1';

  signal in_valid : std_logic := '0';

  signal x_digit_in  : sd_digit_t := SD_ZERO;
  signal y_digit_in  : sd_digit_t := SD_ZERO;

  signal p_digit_out : sd_digit_t := SD_ZERO;
  signal out_valid   : std_logic := '0';

  -- FIFO1 between core and recon
  signal p_buf_vld    : std_logic := '0';
  signal p_buf_dig    : sd_digit_t := SD_ZERO;
  signal recon_accept : std_logic := '0';

  -- recon
  signal start_recon : std_logic := '0';
  signal recon_w     : w_fixed_t := (others => '0');
  signal recon_vld   : std_logic := '0';
  signal recon_cnt   : integer range 0 to N_OUT_DIGITS_TB := 0;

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
    -- xv and yv already scaled by W_SCALE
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

  -- Fractional MSDF digit generator for numbers in [-1,1) represented as fixed-point integer x_i.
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

  -- recon always free-running
  recon_ce <= '1';

  ---------------------------------------------------------------------------
  -- DUT
  ---------------------------------------------------------------------------
  dut : entity work.new_msdf_core_seq_r2
    port map (
      clk         => clk,
      rst_n       => rst_n,
      ce          => core_ce,
      x_digit_in  => x_digit_in,
      y_digit_in  => y_digit_in,
      in_valid    => in_valid,
      p_digit_out => p_digit_out,
      out_valid   => out_valid
    );

  ---------------------------------------------------------------------------
  -- FIFO1: POP then PUSH (push wins)
  ---------------------------------------------------------------------------
  process(clk)
  begin
    if rising_edge(clk) then
      if (rst_n = '0') or (start_recon = '1') then
        p_buf_vld <= '0';
        p_buf_dig <= SD_ZERO;
      else
        -- POP (recon consumes buffered digit)
        if (recon_ce = '1') and (p_buf_vld = '1') then
          p_buf_vld <= '0';
        end if;

        -- PUSH (capture core output pulse)
        if out_valid = '1' then
          p_buf_vld <= '1';
          p_buf_dig <= p_digit_out;
        end if;
      end if;
    end if;
  end process;

  recon_accept <= '1' when (recon_ce = '1' and p_buf_vld = '1') else '0';

  ---------------------------------------------------------------------------
  -- Recon (free-running CE)
  ---------------------------------------------------------------------------
  u_recon : entity work.msdf_mul_otfc_recon_r2
    generic map (
      CA_BITS    => 28,
      MAX_DIGITS => N_OUT_DIGITS_TB
    )
    port map (
      clk         => clk,
      rst_n       => rst_n,
      ce          => recon_ce,
      start       => start_recon,
      in_valid    => recon_accept,
      d_in        => p_buf_dig,
      recon_out   => recon_w,
      out_valid   => recon_vld,
      digit_count => recon_cnt
    );

  ---------------------------------------------------------------------------
  -- Stimulus
  ---------------------------------------------------------------------------
  stim : process
    type mode_t is (NO_STALL, RAND_CE_STALL);

    variable seed : integer := 19;

    variable cyc        : integer := 0;
    variable acc_steps  : integer := 0;  -- accepted steps: core_ce=1 and in_valid=1
    variable in_idx     : integer := 0;  -- which input digit index (0..N_IN-1)
    variable out_pulses : integer := 0;

    variable x_i   : integer;
    variable y_i   : integer;
    variable ref_i : integer;
    variable out_i : integer;

    variable bnd       : integer;
    variable core_ce_n : std_logic;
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
      core_ce     <= '1';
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

    procedure pulse_recon_start is
    begin
      tick_fall;
      start_recon <= '1';
      tick_rise;
      tick_fall;
      start_recon <= '0';
    end procedure;

    -- Vivado-safe PRNG as PROCEDURE (inout is allowed here)
    procedure rand_frac_scaled(seed_io : inout integer; val : out integer) is
      variable r : integer;
      variable v : integer;
    begin
      seed_io := next_seed(seed_io);
      r := seed_io mod (2*W_SCALE - 1);  -- 0..2*W_SCALE-2
      v := r - (W_SCALE - 1);            -- -(W_SCALE-1)..+(W_SCALE-1)
      val := v;
    end procedure;

    procedure run_case(label_s : string; xv : integer; yv : integer; m : mode_t) is
      variable settled_cycles : integer;
    begin
      x_i   := xv;
      y_i   := yv;
      ref_i := ref_mul_fixed(x_i, y_i);

      do_reset;
      pulse_recon_start;

      while recon_cnt < N_OUT_DIGITS_TB loop

        -- choose core_ce for next cycle
        if m = NO_STALL then
          core_ce_n := '1';
        else
          seed := next_seed(seed);
          if (seed mod 10) < 7 then
            core_ce_n := '1';
          else
            core_ce_n := '0';
          end if;
        end if;

        want_step := (core_ce_n = '1') and (acc_steps < TOTAL_ACCEPT_STEPS);

        -- inputs for next accepted step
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

        core_ce <= core_ce_n;

        tick_rise;

        if (core_ce = '1') and (in_valid = '1') then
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

        cyc := cyc + 1;
        if cyc > MAX_CYCLES then
          assert false
            report "TB FAIL: watchdog (" & label_s & ") " &
                   "core_ce=" & std_logic'image(core_ce) &
                   " acc_steps=" & integer'image(acc_steps) &
                   " in_idx=" & integer'image(in_idx) &
                   " out_pulses=" & integer'image(out_pulses) &
                   " recon_cnt=" & integer'image(recon_cnt) &
                   " p_buf_vld=" & std_logic'image(p_buf_vld)
            severity failure;
        end if;

      end loop;

      -- settle recon output a few cycles
      settled_cycles := 0;
      while settled_cycles < 3 loop
        tick_rise;
        settled_cycles := settled_cycles + 1;
      end loop;

      out_i := to_integer(recon_w);

      if abs_i(out_i - ref_i) > bnd then
        assert false
          report "TB FAIL: value mismatch (" & label_s & ") out=" & integer'image(out_i) &
                 " ref=" & integer'image(ref_i) &
                 " bound=" & integer'image(bnd)
          severity failure;
      end if;

      assert out_pulses = N_OUT_DIGITS_TB
        report "TB FAIL: out_pulses mismatch (" & label_s & ") got=" & integer'image(out_pulses) &
               " exp=" & integer'image(N_OUT_DIGITS_TB)
        severity failure;

      report "PASS: " & label_s &
             " out=" & integer'image(out_i) &
             " ref=" & integer'image(ref_i) &
             " bound=" & integer'image(bnd) &
             " out_pulses=" & integer'image(out_pulses) &
             " recon_cnt=" & integer'image(recon_cnt)
        severity note;
    end procedure;

    procedure run_random_suite(m : mode_t; label_s : string) is
      variable i  : integer;
      variable xv : integer;
      variable yv : integer;
    begin
      report "========================================" severity note;
      report "RANDOM SUITE: " & label_s severity note;
      report "========================================" severity note;

      i := 0;
      while i < N_RAND_TESTS loop
        rand_frac_scaled(seed, xv);
        rand_frac_scaled(seed, yv);

        if (xv = 0) and (yv = 0) then
          xv := W_SCALE/2;
          yv := W_SCALE/4;
        end if;

        run_case(label_s & "_T" & integer'image(i), xv, yv, m);
        i := i + 1;
      end loop;
    end procedure;

  begin
    bnd := tail_bound_lsb(N_OUT_DIGITS_TB);

    -- Directed sanity
    run_case("FRAC_NO_STALL_0p5x0p5",    (W_SCALE/2),   (W_SCALE/2),   NO_STALL);
    run_case("FRAC_NO_STALL_0p75x0p25",  (3*W_SCALE)/4, (W_SCALE/4),   NO_STALL);
    run_case("FRAC_NO_STALL_-0p5x0p5",   -(W_SCALE/2),  (W_SCALE/2),   NO_STALL);
    run_case("FRAC_NO_STALL_0p9x-0p9",   (9*W_SCALE)/10, -(9*W_SCALE)/10, NO_STALL);

    -- Random suites
    run_random_suite(NO_STALL,      "RAND_NO_STALL");
    run_random_suite(RAND_CE_STALL, "RAND_CE_STALL");

    report "TB PASSED: core value tests (directed + random) using fractional manual digits OK"
      severity note;
    wait;
  end process;

end architecture;
