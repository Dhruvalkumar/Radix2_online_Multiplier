
-- ============================================================================
-- Testbench 4: Prefix Correctness (Per-Digit) + Final Value Check
--
-- Purpose
--   Go beyond “final product is correct” and verify an *online* property:
--   after every produced product digit, the reconstructed prefix stays within
--   the expected truncation/tail bound relative to the true product.
--
-- What’s new vs TB3
--   TB3 only checks the final reconstructed value after N_OUT digits.
--   TB4 checks the reconstruction after *each accepted output digit* k=1..N_OUT:
--       |recon_prefix(k) - ref_product| <= tail_bound_lsb(k)
--   This is a much stronger statement for MSDF online multiplication because it
--   validates progressive convergence of the output stream.
--
-- How it works
--   - Drives N_IN fractional MSDF digits ([-1,1)) then applies δ flush steps.
--   - Uses a 1-entry FIFO between core and OTFC recon (POP then PUSH; push wins).
--   - “pre_fire” sampling captures exactly when recon will accept a digit
--     (p_buf_vld high before the rising edge), so k_out counts accepted digits.
--   - After every accepted digit, checks recon_w against ref_mul_fixed(x,y)
--     with bound_k = tail_bound_lsb(k_out).
--   - Also checks final value (k=N_OUT), out_pulses=N_OUT, and acc_steps=N_IN+δ.
--
-- Pass criteria
--   For every k=1..N_OUT:
--     |to_integer(recon_w) - ref_i| <= tail_bound_lsb(k)
--   And at the end:
--     out_pulses = N_OUT_DIGITS, acc_steps = N_IN_DIGITS + δ.
--
-- Notes
--   A time-0 v_hat U/X warning may appear before reset; post-reset behavior is
--   what is validated here.
-- ============================================================================




library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

entity tb_core_value_frac_digits_rand_prefix is
end entity;


------test bench number 4

architecture tb of tb_core_value_frac_digits_rand_prefix is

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

  function sd_to_str(d : sd_digit_t) return string is
  begin
    if d = SD_NEG1 then
      return "-1";
    elsif d = SD_ZERO then
      return " 0";
    elsif d = SD_POS1 then
      return "+1";
    else
      return "??";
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
  -- Stimulus + checks
  ---------------------------------------------------------------------------
  stim : process
    type mode_t is (NO_STALL, RAND_CE_STALL);

    variable seed       : integer := 19;

    variable cyc        : integer := 0;
    variable acc_steps  : integer := 0;  -- accepted steps: core_ce=1 and in_valid=1
    variable in_idx     : integer := 0;  -- which input digit index
    variable out_pulses : integer := 0;

    variable x_i   : integer;
    variable y_i   : integer;
    variable ref_i : integer;
    variable out_i : integer;

    variable core_ce_n : std_logic;
    variable want_step : boolean;

    -- Per-digit check state
    variable k_out      : integer := 0;  -- how many output digits recon has accepted (TB-side)
    variable pre_fire   : boolean;
    variable pre_dig    : sd_digit_t := SD_ZERO;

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
      k_out      := 0;
    end procedure;

    procedure pulse_recon_start is
    begin
      tick_fall;
      start_recon <= '1';
      tick_rise;
      tick_fall;
      start_recon <= '0';
    end procedure;

    procedure rand_frac_scaled(seed_inout : inout integer; val : out integer) is
      variable r : integer;
    begin
      -- generate in range [-(W_SCALE-1), +(W_SCALE-1)] (stays within [-1,1))
      seed_inout := next_seed(seed_inout);
      r := seed_inout mod (2*W_SCALE - 1); -- 0..2*W_SCALE-2
      val := r - (W_SCALE - 1);            -- -(W_SCALE-1)..+(W_SCALE-1)
    end procedure;

    procedure run_case(label_s : string; xv : integer; yv : integer; m : mode_t) is
      variable settled_cycles : integer;
      variable bound_k        : integer;
      variable recon_now      : integer;
    begin
      x_i   := xv;
      y_i   := yv;
      ref_i := ref_mul_fixed(x_i, y_i);

      do_reset;
      pulse_recon_start;

      -- run until recon consumed N_OUT digits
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

        -- PRE-SAMPLE recon "fire" and digit (before the rising edge updates the FIFO)
        pre_fire := (recon_ce = '1') and (p_buf_vld = '1');
        pre_dig  := p_buf_dig;

        tick_rise;

        -- accepted step bookkeeping
        if (core_ce = '1') and (in_valid = '1') then
          acc_steps := acc_steps + 1;
          if in_idx < N_IN_DIGITS_TB then
            in_idx := in_idx + 1;
          end if;
        end if;

        -- core out_valid bookkeeping
        if out_valid = '1' then
          out_pulses := out_pulses + 1;
          assert is_valid_sd_digit(p_digit_out)
            report "TB FAIL: illegal p_digit_out when out_valid=1 (" & label_s & ")"
            severity failure;
        end if;

        -- PER-DIGIT PREFIX CHECK:
        -- Every time recon accepted a digit (pre_fire), check recon_w vs true product with bound(k).
        if pre_fire then
          k_out := k_out + 1;
          bound_k := tail_bound_lsb(k_out);
          recon_now := to_integer(recon_w);

          if abs_i(recon_now - ref_i) > bound_k then
            assert false
              report "TB FAIL: prefix mismatch (" & label_s & ") " &
                     "k=" & integer'image(k_out) &
                     " p=" & sd_to_str(pre_dig) &
                     " recon=" & integer'image(recon_now) &
                     " ref=" & integer'image(ref_i) &
                     " bound_k=" & integer'image(bound_k)
              severity failure;
          end if;
        end if;

        -- watchdog
        cyc := cyc + 1;
        if cyc > MAX_CYCLES then
          assert false
            report "TB FAIL: watchdog (" & label_s & ") " &
                   "core_ce=" & std_logic'image(core_ce) &
                   " acc_steps=" & integer'image(acc_steps) &
                   " in_idx=" & integer'image(in_idx) &
                   " out_pulses=" & integer'image(out_pulses) &
                   " recon_cnt=" & integer'image(recon_cnt) &
                   " k_out=" & integer'image(k_out) &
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

      -- final check with full-length bound
      if abs_i(out_i - ref_i) > tail_bound_lsb(N_OUT_DIGITS_TB) then
        assert false
          report "TB FAIL: final mismatch (" & label_s & ") out=" & integer'image(out_i) &
                 " ref=" & integer'image(ref_i) &
                 " bound=" & integer'image(tail_bound_lsb(N_OUT_DIGITS_TB))
          severity failure;
      end if;

      assert out_pulses = N_OUT_DIGITS_TB
        report "TB FAIL: out_pulses mismatch (" & label_s & ") got=" & integer'image(out_pulses) &
               " exp=" & integer'image(N_OUT_DIGITS_TB)
        severity failure;

      assert acc_steps = TOTAL_ACCEPT_STEPS
        report "TB FAIL: acc_steps mismatch (" & label_s & ") got=" & integer'image(acc_steps) &
               " exp=" & integer'image(TOTAL_ACCEPT_STEPS)
        severity failure;

      report "PASS: " & label_s &
             " out=" & integer'image(out_i) &
             " ref=" & integer'image(ref_i) &
             " bound=" & integer'image(tail_bound_lsb(N_OUT_DIGITS_TB)) &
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
    recon_ce <= '1'; -- recon always free-running

    -- Directed sanity
    run_case("FRAC_NO_STALL_0p5x0p5",   (W_SCALE/2),    (W_SCALE/2),    NO_STALL);
    run_case("FRAC_NO_STALL_0p75x0p25", (3*W_SCALE)/4,  (W_SCALE/4),    NO_STALL);
    run_case("FRAC_NO_STALL_-0p5x0p5",  -(W_SCALE/2),   (W_SCALE/2),    NO_STALL);
    run_case("FRAC_NO_STALL_0p9x-0p9",  (9*W_SCALE)/10, -(9*W_SCALE)/10, NO_STALL);

    -- Random suites
    run_random_suite(NO_STALL,      "RAND_NO_STALL");
    run_random_suite(RAND_CE_STALL, "RAND_CE_STALL");

    report "TB PASSED: per-digit prefix checks + final checks OK" severity note;
    wait;
  end process;

end architecture;
