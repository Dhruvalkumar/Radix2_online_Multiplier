
----this test bench is running test bench and using updated core for the teting purpose but you can refer this for underrstanding and the final output matching ---
-- ============================================================================
-- tb_core_internal_invariants_step4_v5_norecon
--
-- Purpose
--   Step-4 (v5) *internal invariants* verification for the updated debug core:
--     entity: new_msdf_core_seq_r2_dbg_clean
--   This TB is intentionally "NO-RECON": it does not use the external OTFC recon
--   module. Instead, it reconstructs the output value directly by accumulating
--   the streamed p_digit_out weights (2^-k) into tb_prefix.
--
-- What this TB validates (on every accepted step)
--   A step is "accepted" only when: (ce='1' and in_valid='1')
--
--   1) State register update correctness
--        After an accepted step:
--          W_reg(next) = pre_W_next
--      (pre_* are snapshots taken after full delta-settle, before the rising edge)
--
--   2) Residual/V-step math identity
--          V = 2*W + E
--      checked as:
--          pre_V = w_shift_left_1(pre_W_reg) + pre_E
--
--   3) v_hat extraction identity
--          v_hat = v_to_vhat(V)
--
--   4) Init-mode behavior (first δ accepted steps)
--        init_mode = '1' for init_cnt_q < ONLINE_DELAY_MUL (δ)
--        While init_mode='1':
--          - p_raw must be 0
--          - W_next must equal V   (no subtraction yet)
--
--   5) Normal-mode behavior (after init)
--        While init_mode='0':
--          - p_raw must equal SELM(v_hat) using package thresholds:
--              selm_expected(pre_vhat)
--          - W_next must equal V - p:
--              pre_W_next = w_fixed_t(pre_V - sd_to_w_fixed(pre_praw))
--
-- Output / timing contract checks (online delay δ)
--   When out_valid='1' the TB asserts:
--     - out_valid only happens on accepted steps
--     - out_valid never occurs during init_mode
--     - acc_steps > δ
--     - out_pulses = acc_steps - δ
--     - p_digit_out is a legal signed digit
--
-- End-of-case numeric check (direct TB accumulation)
--   tb_prefix is accumulated from p_digit_out as:
--     tb_prefix += p(k) * (W_SCALE / 2^k)
--   Final comparison:
--     |tb_prefix - ref_mul_fixed(x,y)| <= tail_bound_lsb(N_OUT_DIGITS_TB)
--   (tail_bound_lsb is the same safe final bound used in earlier value TBs)
--
-- Stimulus
--   - Directed fractional cases:
--       0.5*0.5, 0.75*0.25, -0.5*0.5
--   - Random fractional suite (N_RAND_TESTS) in two modes:
--       NO_STALL and RAND_CE_STALL (≈70% ce=1)
--   Input digits are generated from fixed-point fractional values in [-1,1).
--
-- Notes
--   - The time-0 "v_hat contains U/X" warning can appear before reset settles;
--     the TB only enforces invariants on accepted steps after reset and after
--     explicit delta settling (settle_deltas(10)) before sampling debug taps.
--   - This TB is a strong sanity proof that the updated core’s internal math,
--     digit selection mapping, and δ timing law remain consistent under stalls.
-- ============================================================================



library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

entity tb_core_internal_invariants_step4_v5_norecon is
end entity;

architecture tb of tb_core_internal_invariants_step4_v5_norecon is

  constant CLK_PERIOD : time := 10 ns;

  constant N_IN_DIGITS_TB  : integer := 16;
  constant N_OUT_DIGITS_TB : integer := 16;

  constant TOTAL_ACCEPT_STEPS : integer := N_IN_DIGITS_TB + ONLINE_DELAY_MUL;

  constant MAX_CYCLES   : integer := 600000;
  constant N_RAND_TESTS : integer := 50;

  signal clk   : std_logic := '0';
  signal rst_n : std_logic := '0';

  signal core_ce  : std_logic := '1';
  signal in_valid : std_logic := '0';

  signal x_digit_in  : sd_digit_t := SD_ZERO;
  signal y_digit_in  : sd_digit_t := SD_ZERO;

  signal p_digit_out : sd_digit_t := SD_ZERO;
  signal out_valid   : std_logic := '0';

  -- debug taps
  signal dbg_w_reg     : w_fixed_t;
  signal dbg_w_next    : w_fixed_t;
  signal dbg_h1_term   : w_fixed_t;
  signal dbg_v_term    : v_fixed_t;
  signal dbg_v_hat     : v_hat_t;
  signal dbg_p_raw     : sd_digit_t;
  signal dbg_init_mode : std_logic;

begin

  clk <= not clk after CLK_PERIOD/2;

  dut : entity work.new_msdf_core_seq_r2_dbg_clean
    port map (
      clk         => clk,
      rst_n       => rst_n,
      ce          => core_ce,
      x_digit_in  => x_digit_in,
      y_digit_in  => y_digit_in,
      in_valid    => in_valid,
      p_digit_out => p_digit_out,
      out_valid   => out_valid,

      dbg_w_reg     => dbg_w_reg,
      dbg_w_next    => dbg_w_next,
      dbg_h1_term   => dbg_h1_term,
      dbg_v_term    => dbg_v_term,
      dbg_v_hat     => dbg_v_hat,
      dbg_p_raw     => dbg_p_raw,
      dbg_init_mode => dbg_init_mode
    );

  stim : process
    type mode_t is (NO_STALL, RAND_CE_STALL);

    variable seed_sv : integer := 19;

    function next_seed(s : integer) return integer is
    begin
      return (s * 17 + 5) mod 65521;
    end function;

    procedure settle_deltas(n : integer) is
      variable i : integer;
    begin
      i := 0;
      while i < n loop
        wait for 0 ns;
        i := i + 1;
      end loop;
    end procedure;

    procedure rand_frac_scaled(variable seed : inout integer; variable v : out integer) is
      variable r : integer;
    begin
      seed := next_seed(seed);
      r := seed mod (2*W_SCALE - 1);
      v := r - (W_SCALE - 1);
    end procedure;

    function abs_i(x : integer) return integer is
    begin
      if x < 0 then return -x; else return x; end if;
    end function;

    function ref_mul_fixed(xv : integer; yv : integer) return integer is
    begin
      return (xv * yv) / W_SCALE;
    end function;

    function tail_bound_lsb(L : integer) return integer is
      variable e : integer;
    begin
      e := W_FRAC_BITS - L;
      if e <= 0 then return 2; else return (2**e) + 2; end if;
    end function;

    function frac_sd_digit(x_i : integer; digit_idx : integer) return sd_digit_t is
      variable mag    : integer;
      variable bitpos : integer;
      variable b      : integer;
      variable d      : sd_digit_t;
    begin
      if (digit_idx < 0) or (digit_idx >= N_IN_DIGITS_TB) then
        return SD_ZERO;
      end if;

      if x_i < 0 then mag := -x_i; else mag := x_i; end if;

      bitpos := (W_FRAC_BITS - 1) - digit_idx;
      if bitpos < 0 then
        b := 0;
      else
        b := (mag / (2**bitpos)) mod 2;
      end if;

      if b = 1 then d := SD_POS1; else d := SD_ZERO; end if;

      if x_i < 0 then
        if d = SD_POS1 then return SD_NEG1; else return SD_ZERO; end if;
      else
        return d;
      end if;
    end function;

    procedure prefix_accum(variable acc : inout integer; constant d : in sd_digit_t; constant k : in integer) is
      variable di : integer;
      variable w  : integer;
    begin
      if k <= 0 then return; end if;
      di := to_integer(d);
      w  := W_SCALE / (2**k);
      acc := acc + (di * w);
    end procedure;

    function selm_expected(vh : v_hat_t) return sd_digit_t is
      variable vhs : signed(vh'range);
    begin
      vhs := signed(vh);

      if (vhs >= to_signed(SELM_POS_MIN_S, TOP_V_BITS)) and (vhs <= to_signed(SELM_POS_MAX_S, TOP_V_BITS)) then
        return SD_POS1;
      elsif (vhs >= to_signed(SELM_ZERO_MIN_S, TOP_V_BITS)) and (vhs <= to_signed(SELM_ZERO_MAX_S, TOP_V_BITS)) then
        return SD_ZERO;
      elsif (vhs >= to_signed(SELM_NEG_MIN_S, TOP_V_BITS)) and (vhs <= to_signed(SELM_NEG_MAX_S, TOP_V_BITS)) then
        return SD_NEG1;
      else
        return SD_ZERO;
      end if;
    end function;

    procedure do_reset is
    begin
      wait until falling_edge(clk);
      rst_n <= '0';
      core_ce <= '1';
      in_valid <= '0';
      x_digit_in <= SD_ZERO;
      y_digit_in <= SD_ZERO;

      wait until rising_edge(clk);
      wait until rising_edge(clk);

      wait until falling_edge(clk);
      rst_n <= '1';
      wait until rising_edge(clk);
      settle_deltas(2);
    end procedure;

    procedure run_case(label_s : string; xv : integer; yv : integer; m : mode_t) is
      variable cyc        : integer;
      variable acc_steps  : integer;
      variable in_idx     : integer;

      variable out_pulses : integer;
      variable tb_prefix  : integer;

      variable x_i   : integer;
      variable y_i   : integer;
      variable ref_i : integer;

      variable bnd_final : integer;

      variable core_ce_n : std_logic;
      variable want_step : boolean;
      variable actual_step : boolean;

      -- PRE-edge snapshots (MUST be taken after full delta settle)
      variable pre_w_reg  : w_fixed_t;
      variable pre_w_next : w_fixed_t;
      variable pre_e      : w_fixed_t;
      variable pre_v      : v_fixed_t;
      variable pre_vhat   : v_hat_t;
      variable pre_praw   : sd_digit_t;
      variable pre_init   : std_logic;

      variable exp_p : sd_digit_t;
    begin
      x_i := xv;
      y_i := yv;
      ref_i := ref_mul_fixed(x_i, y_i);

      cyc := 0;
      acc_steps := 0;
      in_idx := 0;
      out_pulses := 0;
      tb_prefix := 0;

      bnd_final := tail_bound_lsb(N_OUT_DIGITS_TB);

      do_reset;

      while out_pulses < N_OUT_DIGITS_TB loop

        if m = NO_STALL then
          core_ce_n := '1';
        else
          seed_sv := next_seed(seed_sv);
          if (seed_sv mod 10) < 7 then core_ce_n := '1'; else core_ce_n := '0'; end if;
        end if;

        want_step := (core_ce_n = '1') and (acc_steps < TOTAL_ACCEPT_STEPS);

        wait until falling_edge(clk);

        if in_idx < N_IN_DIGITS_TB then
          x_digit_in <= frac_sd_digit(x_i, in_idx);
          y_digit_in <= frac_sd_digit(y_i, in_idx);
        else
          x_digit_in <= SD_ZERO;
          y_digit_in <= SD_ZERO;
        end if;

        core_ce <= core_ce_n;

        if want_step then
          in_valid <= '1';
        else
          in_valid <= '0';
        end if;

        -- IMPORTANT: let the multi-process comb chain settle fully
        settle_deltas(10);

        pre_w_reg  := dbg_w_reg;
        pre_w_next := dbg_w_next;
        pre_e      := dbg_h1_term;
        pre_v      := dbg_v_term;
        pre_vhat   := dbg_v_hat;
        pre_praw   := dbg_p_raw;
        pre_init   := dbg_init_mode;

        wait until rising_edge(clk);
        settle_deltas(2);

        actual_step := (core_ce = '1') and (in_valid = '1');

        if actual_step then
          acc_steps := acc_steps + 1;
          if in_idx < N_IN_DIGITS_TB then
            in_idx := in_idx + 1;
          end if;

          assert dbg_w_reg = pre_w_next
            report "TB FAIL: W_reg != pre W_next (" & label_s & ") acc_steps=" & integer'image(acc_steps) &
                   " W_reg=" & integer'image(to_integer(dbg_w_reg)) &
                   " preWnext=" & integer'image(to_integer(pre_w_next))
            severity failure;

          assert pre_v = (w_shift_left_1(pre_w_reg) + pre_e)
            report "TB FAIL: V != 2W + E (" & label_s & ") acc_steps=" & integer'image(acc_steps)
            severity failure;

          assert pre_vhat = v_to_vhat(pre_v)
            report "TB FAIL: v_hat != v_to_vhat(V) (" & label_s & ") acc_steps=" & integer'image(acc_steps)
            severity failure;

          if pre_init = '1' then
            assert pre_praw = SD_ZERO
              report "TB FAIL: init but p_raw != 0 (" & label_s & ") acc_steps=" & integer'image(acc_steps)
              severity failure;

            assert pre_w_next = w_fixed_t(pre_v)
              report "TB FAIL: init but W_next != V (" & label_s & ") acc_steps=" & integer'image(acc_steps)
              severity failure;
          else
            exp_p := selm_expected(pre_vhat);

            assert pre_praw = exp_p
              report "TB FAIL: p_raw != SELM(v_hat) (" & label_s & ") acc_steps=" & integer'image(acc_steps)
              severity failure;

            assert pre_w_next = w_fixed_t(pre_v - sd_to_w_fixed(pre_praw))
              report "TB FAIL: W_next != V - p (" & label_s & ") acc_steps=" & integer'image(acc_steps)
              severity failure;
          end if;
        end if;

        if out_valid = '1' then
          out_pulses := out_pulses + 1;

          assert actual_step
            report "TB FAIL: out_valid without accepted step (" & label_s & ")"
            severity failure;

          assert pre_init = '0'
            report "TB FAIL: out_valid during init (" & label_s & ") acc_steps=" & integer'image(acc_steps)
            severity failure;

          assert is_valid_sd_digit(p_digit_out)
            report "TB FAIL: illegal p_digit_out (" & label_s & ")"
            severity failure;

          assert acc_steps > ONLINE_DELAY_MUL
            report "TB FAIL: out_valid before delta (" & label_s & ") acc_steps=" & integer'image(acc_steps)
            severity failure;

          assert out_pulses = (acc_steps - ONLINE_DELAY_MUL)
            report "TB FAIL: delta timing mismatch (" & label_s & ") out_pulses=" &
                   integer'image(out_pulses) & " acc_steps=" & integer'image(acc_steps)
            severity failure;

          prefix_accum(tb_prefix, p_digit_out, out_pulses);
        end if;

        cyc := cyc + 1;
        if cyc > MAX_CYCLES then
          assert false
            report "TB FAIL: watchdog (" & label_s & ") acc_steps=" & integer'image(acc_steps) &
                   " out_pulses=" & integer'image(out_pulses)
            severity failure;
        end if;

      end loop;

      if abs_i(tb_prefix - ref_i) > bnd_final then
        assert false
          report "TB FAIL: value mismatch (" & label_s & ") out=" & integer'image(tb_prefix) &
                 " ref=" & integer'image(ref_i) &
                 " bound=" & integer'image(bnd_final)
          severity failure;
      end if;

      assert acc_steps = TOTAL_ACCEPT_STEPS
        report "TB FAIL: acc_steps mismatch (" & label_s & ") acc_steps=" & integer'image(acc_steps) &
               " exp=" & integer'image(TOTAL_ACCEPT_STEPS)
        severity failure;

      report "PASS: " & label_s &
             " out=" & integer'image(tb_prefix) &
             " ref=" & integer'image(ref_i) &
             " out_pulses=" & integer'image(out_pulses) &
             " acc_steps=" & integer'image(acc_steps)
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
        rand_frac_scaled(seed_sv, xv);
        rand_frac_scaled(seed_sv, yv);

        if (xv = 0) and (yv = 0) then
          xv := W_SCALE/2;
          yv := W_SCALE/4;
        end if;

        run_case(label_s & "_T" & integer'image(i), xv, yv, m);
        i := i + 1;
      end loop;
    end procedure;

  begin
    run_case("STEP4_V5_NR_0p5x0p5",   (W_SCALE/2),   (W_SCALE/2),   NO_STALL);
    run_case("STEP4_V5_NR_0p75x0p25", (3*W_SCALE)/4, (W_SCALE/4),   NO_STALL);
    run_case("STEP4_V5_NR_-0p5x0p5",  -(W_SCALE/2),  (W_SCALE/2),   NO_STALL);

    run_random_suite(NO_STALL,      "STEP4_V5_NR_RAND_NO_STALL");
    run_random_suite(RAND_CE_STALL, "STEP4_V5_NR_RAND_CE_STALL");

    report "TB PASSED: step4(v5) invariants + delta + direct-recon value checks OK"
      severity note;
    wait;
  end process;

end architecture;


