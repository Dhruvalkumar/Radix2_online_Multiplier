

---- There is no testbench_7 for this project due to name mismatching so this is the working test bench for the core_seq_dbg and few more will come after this ---


library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;
use work.msdf_mul_pkg_r2_tb.all;

entity tb_step8_corner_cases_strict is
end entity;

architecture tb of tb_step8_corner_cases_strict is

  --------------------------------------------------------------------
  -- Clocking
  --------------------------------------------------------------------
  constant CLK_PERIOD : time := 10 ns;

  signal clk   : std_logic := '0';
  signal rst_n : std_logic := '0';

  --------------------------------------------------------------------
  -- Step7 configuration (match Step5/6 style)
  --------------------------------------------------------------------
  constant OUT_DIGITS : integer := 19; -- number of output digits to accept/reconstruct
  constant IN_DIGITS  : integer := OUT_DIGITS + ONLINE_DELAY_MUL; -- = 19 + 3 = 22

  constant SHIFT_OUT_TO_WSCALE : integer := OUT_DIGITS - W_FRAC_BITS; -- 19-12=7

  constant FIFO_DEPTH : integer := 64;

  -- Final acceptance bound (same as Step5/6 printouts)
  constant FINAL_BOUND : integer := 2;

  -- Safety limits to avoid infinite loops if something is broken
  constant MAX_PHASEA_CYC : integer := 4000;
  constant MAX_DRAIN_CYC  : integer := 4000;

  --------------------------------------------------------------------
  -- DUT I/O
  --------------------------------------------------------------------
  signal ce        : std_logic := '0';
  signal in_valid  : std_logic := '0';
  signal x_digit_in : sd_digit_t := SD_ZERO;
  signal y_digit_in : sd_digit_t := SD_ZERO;

  signal p_digit_out : sd_digit_t;
  signal out_valid   : std_logic;

  -- debug taps (unused but connected)
  signal dbg_w_reg     : w_fixed_t;
  signal dbg_w_next    : w_fixed_t;
  signal dbg_h1_term   : w_fixed_t;
  signal dbg_v_term    : v_fixed_t;
  signal dbg_v_hat     : v_hat_t;
  signal dbg_p_raw     : sd_digit_t;
  signal dbg_init_mode : std_logic;

  --------------------------------------------------------------------
  -- Types for digit vectors/logs
  --------------------------------------------------------------------
  type digit_vec_t is array (0 to IN_DIGITS-1) of sd_digit_t;
  type digit_log_t is array (0 to OUT_DIGITS-1) of sd_digit_t;
  type fifo_mem_t  is array (0 to FIFO_DEPTH-1) of sd_digit_t;

  --------------------------------------------------------------------
  -- Helper functions
  --------------------------------------------------------------------
  function iabs(x : integer) return integer is
  begin
    if x < 0 then return -x; else return x; end if;
  end function;

  function imin(a : integer; b : integer) return integer is
  begin
    if a < b then return a; else return b; end if;
  end function;

  function pow2(e : integer) return integer is
    variable r : integer := 1;
    variable i : integer;
  begin
    if e <= 0 then
      return 1;
    end if;
    for i in 1 to e loop
      r := r * 2;
    end loop;
    return r;
  end function;

  function prefix_bound_k(k : integer) return integer is
    -- Conservative and monotone:
    --   truncation tail (scaled to W_SCALE) <= 2^(W_FRAC_BITS-k) for k<=W_FRAC_BITS, else <=1
    -- plus a small constant slack for online arithmetic / selection conservatism.
    variable tail : integer;
  begin
    if k <= W_FRAC_BITS then
      tail := pow2(W_FRAC_BITS - k);
    else
      tail := 1;
    end if;
    return tail + FINAL_BOUND;
  end function;

  --------------------------------------------------------------------
  -- Build IN_DIGITS MSDF fractional digits for a fixed-point scaled integer
  -- Convention:
  --   value real = val_scaled / 2^W_FRAC_BITS
  -- Represent it exactly with IN_DIGITS fractional bits by using:
  --   val_high = val_scaled * 2^(IN_DIGITS - W_FRAC_BITS)
  -- and output bits MSDF-first as digits {0, +1} (or {0, -1} for negative).
  --------------------------------------------------------------------
  procedure build_digits_from_scaled(
    val_scaled : in integer;
    digits     : out digit_vec_t
  ) is
    variable sign_i  : integer;
    variable vabs    : integer;
    variable val_high: integer;
    variable i       : integer;
    variable bitpos  : integer;
    variable w       : integer;
    variable b       : integer;
  begin
    -- default
    for i in 0 to IN_DIGITS-1 loop
      digits(i) := SD_ZERO;
    end loop;

    if val_scaled = 0 then
      return;
    end if;

    if val_scaled > 0 then sign_i := 1; else sign_i := -1; end if;

    vabs := iabs(val_scaled);

    -- scale up to IN_DIGITS fractional bits
    val_high := vabs * pow2(IN_DIGITS - W_FRAC_BITS);

    -- emit MSDF-first digits: digit at index i has weight 2^-(i+1)
    for i in 0 to IN_DIGITS-1 loop
      bitpos := (IN_DIGITS - 1) - i;      -- MSB .. LSB
      w      := pow2(bitpos);
      b      := (val_high / w) mod 2;     -- 0 or 1
      digits(i) := to_sd_digit(sign_i * b);
    end loop;
  end procedure;

begin

  --------------------------------------------------------------------
  -- Clock generator
  --------------------------------------------------------------------
  clk_proc : process
  begin
    while true loop
      clk <= '0';
      wait for CLK_PERIOD/2;
      clk <= '1';
      wait for CLK_PERIOD/2;
    end loop;
  end process;

  --------------------------------------------------------------------
  -- DUT
  --------------------------------------------------------------------
  dut_core : entity work.new_msdf_core_seq_r2_dbg_clean
    port map (
      clk         => clk,
      rst_n       => rst_n,
      ce          => ce,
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

  --------------------------------------------------------------------
  -- Main stimulus / checks
  --------------------------------------------------------------------
  stim : process
    -- corner case table
    constant MAXP : integer := W_SCALE - 1;   -- +4095
    constant MAXN : integer := -(W_SCALE - 1);-- -4095
    constant EPS  : integer := 1;             -- 1 LSB in W_SCALE domain

    constant ALT_A : integer := 2730; -- 0xAAA (12-bit alternating)
    constant ALT_5 : integer := 1365; -- 0x555

    type int_arr_t is array (natural range <>) of integer;
    constant X_CASES : int_arr_t := (
      0,
      EPS,
      -EPS,
      MAXP,
      MAXP,
      MAXN,
      2048,   -- 0.5
      2048,   -- 0.5
      1024,   -- 0.25
      3072,   -- 0.75
      ALT_A,
      ALT_5,
      1365,   -- ~0.333
      2730,   -- ~0.666
      MAXP,
      MAXN,
      2047,   -- 0.5 - 1LSB
      2049    -- 0.5 + 1LSB
    );

    constant Y_CASES : int_arr_t := (
      0,
      MAXP,
      MAXP,
      MAXP,
      MAXN,
      MAXN,
      2048,   -- 0.5
      -2048,  -- -0.5
      3072,   -- 0.75
      -1024,  -- -0.25
      ALT_5,
      ALT_A,
      2730,
      1365,
      EPS,
      EPS,
      2049,
      2047
    );

    constant N_CASES : integer := X_CASES'length;

    -- per-case generated digit streams
    variable x_digits : digit_vec_t;
    variable y_digits : digit_vec_t;

    -- FIFO + logs
    variable fifo      : fifo_mem_t;
    variable wptr      : integer range 0 to FIFO_DEPTH-1;
    variable rptr      : integer range 0 to FIFO_DEPTH-1;
    variable fifo_cnt  : integer range 0 to FIFO_DEPTH;

    variable push_log  : digit_log_t;
    variable pop_log   : digit_log_t;

    variable push_count : integer;
    variable pop_count  : integer;

    -- recon / prefix
    variable recon_cnt    : integer;
    variable prefix_high  : integer; -- sum p_k * 2^(OUT_DIGITS-k)
    variable prefix_scaled: integer;
    variable ref_scaled   : integer;
    variable err_i        : integer;
    variable bnd_i        : integer;

    -- loop control
    variable case_i  : integer;
    variable mode    : integer;
    variable cyc     : integer;
    variable in_ptr  : integer; -- accepted input digits (0..IN_DIGITS)
    variable step_en : boolean;

    -- pop control
    variable recon_accept : boolean;
    variable do_push      : boolean;
    variable do_pop       : boolean;
    variable pop_digit_i  : sd_digit_t;
    variable p_int        : integer;

    -- reporting
    procedure tb_fail(msg : in string) is
    begin
      assert false report msg severity failure;
    end procedure;

    procedure tb_note(msg : in string) is
    begin
      report msg severity note;
    end procedure;

    function mode_name(m : integer) return string is
    begin
      case m is
        when 0 => return "NO_STALL";
        when 1 => return "CORE_STALL";
        when 2 => return "RECON_STALL";
        when 3 => return "BOTH_STALL";
        when others => return "UNKNOWN";
      end case;
    end function;

    -- deterministic stall pattern generators
    function ce_for_mode(m : integer; c : integer; idx : integer) return std_logic is
    begin
      if (m = 1) or (m = 3) then
        -- stall core periodically (varies with case index)
        if ((c + idx) mod 5 = 0) then
          return '0';
        else
          return '1';
        end if;
      else
        return '1';
      end if;
    end function;

    function recon_accept_for_mode(m : integer; c : integer; idx : integer) return boolean is
    begin
      if (m = 2) or (m = 3) then
        -- stall recon periodically (varies with case index)
        if ((c + (3*idx)) mod 7 = 0) then
          return false;
        else
          return true;
        end if;
      else
        return true;
      end if;
    end function;

  begin

    ------------------------------------------------------------------
    -- Global reset
    ------------------------------------------------------------------
    ce       <= '0';
    in_valid <= '0';
    x_digit_in <= SD_ZERO;
    y_digit_in <= SD_ZERO;

    rst_n <= '0';
    for cyc in 0 to 4 loop
      wait until rising_edge(clk);
    end loop;
    rst_n <= '1';
    wait until rising_edge(clk);

    tb_note("========================================");
    tb_note("STEP7 CORNER-CASE SUITE (strict) start");
    tb_note("IN_DIGITS=" & integer'image(IN_DIGITS) &
            " OUT_DIGITS=" & integer'image(OUT_DIGITS) &
            " W_FRAC_BITS=" & integer'image(W_FRAC_BITS));
    tb_note("========================================");

    ------------------------------------------------------------------
    -- Run all corner cases, each under 4 modes
    ------------------------------------------------------------------
    for case_i in 0 to N_CASES-1 loop
      for mode in 0 to 3 loop

        -- build digit streams for this case
        build_digits_from_scaled(X_CASES(case_i), x_digits);
        build_digits_from_scaled(Y_CASES(case_i), y_digits);

        -- reference output in W_SCALE domain: (x_scaled*y_scaled)/W_SCALE
        ref_scaled := (X_CASES(case_i) * Y_CASES(case_i)) / W_SCALE;

        -- clear FIFO/logs/recon
        for cyc in 0 to FIFO_DEPTH-1 loop
          fifo(cyc) := SD_ZERO;
        end loop;
        for cyc in 0 to OUT_DIGITS-1 loop
          push_log(cyc) := SD_ZERO;
          pop_log(cyc)  := SD_ZERO;
        end loop;

        wptr := 0;
        rptr := 0;
        fifo_cnt := 0;

        push_count := 0;
        pop_count  := 0;

        recon_cnt   := 0;
        prefix_high := 0;

        -- re-reset DUT between runs (sync reset)
        rst_n <= '0';
        ce       <= '0';
        in_valid <= '0';
        x_digit_in <= SD_ZERO;
        y_digit_in <= SD_ZERO;

        wait until rising_edge(clk);
        wait until rising_edge(clk);
        rst_n <= '1';
        wait until rising_edge(clk);

        -- Phase A: feed IN_DIGITS accepted steps with stall modes
        in_ptr := 0;
        cyc    := 0;

        -- prime first cycle drive
        ce       <= '1';
        in_valid <= '1';
        x_digit_in <= x_digits(0);
        y_digit_in <= y_digits(0);

        while true loop
          -- rising edge: core consumes input if (ce & in_valid)
          wait until rising_edge(clk);

          step_en := (ce = '1') and (in_valid = '1');
          if step_en then
            if in_ptr < IN_DIGITS then
              in_ptr := in_ptr + 1;
            end if;
          end if;

          -- decide next cycle drive
          cyc := cyc + 1;

          if in_ptr < IN_DIGITS then
            in_valid <= '1';
            x_digit_in <= x_digits(in_ptr);
            y_digit_in <= y_digits(in_ptr);
          else
            in_valid <= '0';
            x_digit_in <= SD_ZERO;
            y_digit_in <= SD_ZERO;
          end if;

          ce <= ce_for_mode(mode, cyc, case_i);

          -- falling edge: sample DUT out_valid/p_digit_out and update fifo+recon
          wait until falling_edge(clk);

          recon_accept := recon_accept_for_mode(mode, cyc, case_i);

          do_push := (out_valid = '1');

          -- allow pop if recon_accept and (fifo has data OR push provides bypass)
          do_pop := recon_accept and ((fifo_cnt > 0) or do_push);

          -- overflow check (only if push without net pop from full)
          if do_push and (not do_pop) and (fifo_cnt = FIFO_DEPTH) then
            tb_fail("TB FAIL: FIFO overflow in STEP7 case=" &
                    integer'image(case_i) & " mode=" & mode_name(mode));
          end if;

          -- BYPASS: fifo empty and push+pop same cycle
          if do_push and do_pop and (fifo_cnt = 0) then
            pop_digit_i := p_digit_out;

            if push_count >= OUT_DIGITS then
              tb_fail("TB FAIL: push_count exceeded OUT_DIGITS (case=" &
                      integer'image(case_i) & " mode=" & mode_name(mode) & ")");
            end if;
            if pop_count >= OUT_DIGITS then
              tb_fail("TB FAIL: pop_count exceeded OUT_DIGITS (case=" &
                      integer'image(case_i) & " mode=" & mode_name(mode) & ")");
            end if;

            push_log(push_count) := p_digit_out;
            pop_log(pop_count)   := pop_digit_i;

            push_count := push_count + 1;
            pop_count  := pop_count + 1;

          else
            -- normal push into FIFO
            if do_push then
              if push_count >= OUT_DIGITS then
                tb_fail("TB FAIL: push_count exceeded OUT_DIGITS (case=" &
                        integer'image(case_i) & " mode=" & mode_name(mode) & ")");
              end if;

              push_log(push_count) := p_digit_out;
              push_count := push_count + 1;

              -- write into FIFO only if not simultaneously popping from empty bypass
              if fifo_cnt < FIFO_DEPTH then
                fifo(wptr) := p_digit_out;
                if wptr = FIFO_DEPTH-1 then
                  wptr := 0;
                else
                  wptr := wptr + 1;
                end if;
                fifo_cnt := fifo_cnt + 1;
              end if;
            end if;

            -- normal pop from FIFO (must have fifo_cnt>0)
            if do_pop then
              if fifo_cnt = 0 then
                tb_fail("TB FAIL: popped with empty FIFO (case=" &
                        integer'image(case_i) & " mode=" & mode_name(mode) & ")");
              end if;

              pop_digit_i := fifo(rptr);

              if pop_count >= OUT_DIGITS then
                tb_fail("TB FAIL: pop_count exceeded OUT_DIGITS (case=" &
                        integer'image(case_i) & " mode=" & mode_name(mode) & ")");
              end if;

              pop_log(pop_count) := pop_digit_i;
              pop_count := pop_count + 1;

              if rptr = FIFO_DEPTH-1 then
                rptr := 0;
              else
                rptr := rptr + 1;
              end if;
              fifo_cnt := fifo_cnt - 1;
            end if;
          end if;

          -- recon update + prefix check on every accepted output digit
          if do_pop then
            if recon_cnt >= OUT_DIGITS then
              tb_fail("TB FAIL: recon_cnt exceeded OUT_DIGITS (case=" &
                      integer'image(case_i) & " mode=" & mode_name(mode) & ")");
            end if;

            recon_cnt := recon_cnt + 1;
            p_int := sd_to_integer_checked(pop_digit_i);

            -- prefix_high accumulates at OUT_DIGITS fractional scale:
            -- digit #k has weight 2^(OUT_DIGITS-k)
            prefix_high := prefix_high + (p_int * pow2(OUT_DIGITS - recon_cnt));

            -- map to W_SCALE domain by truncating >> SHIFT_OUT_TO_WSCALE
            if SHIFT_OUT_TO_WSCALE > 0 then
              prefix_scaled := prefix_high / pow2(SHIFT_OUT_TO_WSCALE);
            else
              prefix_scaled := prefix_high * pow2(-SHIFT_OUT_TO_WSCALE);
            end if;

            err_i := iabs(prefix_scaled - ref_scaled);
            bnd_i := prefix_bound_k(recon_cnt);

            if err_i > bnd_i then
              tb_fail("TB FAIL: prefix bound violated (case=" & integer'image(case_i) &
                      " mode=" & mode_name(mode) &
                      " k=" & integer'image(recon_cnt) &
                      " prefix=" & integer'image(prefix_scaled) &
                      " ref=" & integer'image(ref_scaled) &
                      " err=" & integer'image(err_i) &
                      " bound=" & integer'image(bnd_i) & ")");
            end if;
          end if;

          -- exit Phase A when all inputs accepted and all expected outputs pushed
          if (in_ptr = IN_DIGITS) then
            if push_count = OUT_DIGITS then
              exit;
            end if;
          end if;

          if cyc > MAX_PHASEA_CYC then
            tb_fail("TB FAIL: Phase A timeout (case=" & integer'image(case_i) &
                    " mode=" & mode_name(mode) &
                    " in_ptr=" & integer'image(in_ptr) &
                    " push_count=" & integer'image(push_count) & ")");
          end if;

        end loop; -- Phase A loop

        -- Phase B: drain FIFO fully with recon always accepting
        ce       <= '1';
        in_valid <= '0';
        x_digit_in <= SD_ZERO;
        y_digit_in <= SD_ZERO;

        cyc := 0;
        while true loop
          wait until rising_edge(clk);
          wait until falling_edge(clk);

          -- no push expected now (out_valid should stay 0)
          do_push := (out_valid = '1');
          if do_push then
            tb_fail("TB FAIL: out_valid asserted during drain phase (case=" &
                    integer'image(case_i) & " mode=" & mode_name(mode) & ")");
          end if;

          -- pop while fifo has data
          if fifo_cnt > 0 then
            pop_digit_i := fifo(rptr);

            if pop_count >= OUT_DIGITS then
              tb_fail("TB FAIL: pop_count exceeded OUT_DIGITS during drain (case=" &
                      integer'image(case_i) & " mode=" & mode_name(mode) & ")");
            end if;

            pop_log(pop_count) := pop_digit_i;
            pop_count := pop_count + 1;

            if rptr = FIFO_DEPTH-1 then
              rptr := 0;
            else
              rptr := rptr + 1;
            end if;
            fifo_cnt := fifo_cnt - 1;

            -- recon step
            recon_cnt := recon_cnt + 1;
            p_int := sd_to_integer_checked(pop_digit_i);

            prefix_high := prefix_high + (p_int * pow2(OUT_DIGITS - recon_cnt));

            if SHIFT_OUT_TO_WSCALE > 0 then
              prefix_scaled := prefix_high / pow2(SHIFT_OUT_TO_WSCALE);
            else
              prefix_scaled := prefix_high * pow2(-SHIFT_OUT_TO_WSCALE);
            end if;

            err_i := iabs(prefix_scaled - ref_scaled);
            bnd_i := prefix_bound_k(recon_cnt);

            if err_i > bnd_i then
              tb_fail("TB FAIL: prefix bound violated in drain (case=" & integer'image(case_i) &
                      " mode=" & mode_name(mode) &
                      " k=" & integer'image(recon_cnt) &
                      " prefix=" & integer'image(prefix_scaled) &
                      " ref=" & integer'image(ref_scaled) &
                      " err=" & integer'image(err_i) &
                      " bound=" & integer'image(bnd_i) & ")");
            end if;
          end if;

          if (fifo_cnt = 0) then
            exit;
          end if;

          cyc := cyc + 1;
          if cyc > MAX_DRAIN_CYC then
            tb_fail("TB FAIL: Drain timeout (case=" & integer'image(case_i) &
                    " mode=" & mode_name(mode) &
                    " fifo_cnt=" & integer'image(fifo_cnt) & ")");
          end if;
        end loop;

        -- strict digit integrity checks
        if push_count /= OUT_DIGITS then
          tb_fail("TB FAIL: push_count != OUT_DIGITS (case=" & integer'image(case_i) &
                  " mode=" & mode_name(mode) &
                  " push_count=" & integer'image(push_count) & ")");
        end if;

        if pop_count /= push_count then
          tb_fail("TB FAIL: pop_count != push_count (case=" & integer'image(case_i) &
                  " mode=" & mode_name(mode) &
                  " pop_count=" & integer'image(pop_count) &
                  " push_count=" & integer'image(push_count) & ")");
        end if;

        if recon_cnt /= push_count then
          tb_fail("TB FAIL: recon_cnt != push_count (case=" & integer'image(case_i) &
                  " mode=" & mode_name(mode) &
                  " recon_cnt=" & integer'image(recon_cnt) &
                  " push_count=" & integer'image(push_count) & ")");
        end if;

        -- verify ordering: every popped digit must match pushed digit at same index
        for cyc in 0 to OUT_DIGITS-1 loop
          if sd_to_integer_checked(pop_log(cyc)) /= sd_to_integer_checked(push_log(cyc)) then
            tb_fail("TB FAIL: drop/dup/order mismatch (case=" & integer'image(case_i) &
                    " mode=" & mode_name(mode) &
                    " idx=" & integer'image(cyc) &
                    " pushed=" & integer'image(sd_to_integer_checked(push_log(cyc))) &
                    " popped=" & integer'image(sd_to_integer_checked(pop_log(cyc))) & ")");
          end if;
        end loop;

        -- final value check (scaled to W_SCALE)
        err_i := iabs(prefix_scaled - ref_scaled);
        if err_i > FINAL_BOUND then
          tb_fail("TB FAIL: final bound violated (case=" & integer'image(case_i) &
                  " mode=" & mode_name(mode) &
                  " out=" & integer'image(prefix_scaled) &
                  " ref=" & integer'image(ref_scaled) &
                  " err=" & integer'image(err_i) &
                  " bound=" & integer'image(FINAL_BOUND) & ")");
        end if;

        tb_note("PASS: STEP7_CASE" & integer'image(case_i) &
                "_" & mode_name(mode) &
                " out=" & integer'image(prefix_scaled) &
                " ref=" & integer'image(ref_scaled) &
                " bound=" & integer'image(FINAL_BOUND));

      end loop; -- mode
    end loop; -- case_i

    tb_note("TB PASSED: STEP7 corner-case suite (strict digit integrity + prefix bound + final bound) OK");
    wait;

  end process;

end architecture;
