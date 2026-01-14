
---This is the first test bench for the core version msdf ----

-- ============================================================================
-- Testbench 1: Core Contract / Handshake Discipline (MSDF radix-2 serial-serial)
--
-- Purpose
--   Verify the core’s timing contract independent of numeric correctness:
--     - A step is accepted only when (ce=1 and in_valid=1)
--     - During the first δ accepted steps (ONLINE_DELAY_MUL), out_valid must be 0
--     - After init, each accepted step must produce exactly one out_valid pulse
--     - When out_valid=0, p_digit_out must hold its previous value (no glitches)
--     - When out_valid=1, p_digit_out must be a legal signed digit {-1,0,+1}
--
-- Method
--   Drive pseudo-random signed-digit inputs and run three stall scenarios:
--     (1) NO_STALL, (2) RAND_CE_STALL, (3) RAND_CE_AND_IV_STALL.
--   Count accepted steps and out_valid pulses and assert the δ+N relationship.
--
-- Pass criteria
--   For N_OUT_DIGITS=16 and δ=ONLINE_DELAY_MUL=3:
--     accepted steps = 19 and out_valid pulses = 16, in all stall modes.
--
-- Notes
--   A time-0 warning about v_hat U/X can appear before reset activity.
--   This TB proves post-reset contract correctness, which is what matters.
-- ============================================================================



library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

entity tb_msdf_mul_core_seq_r2_contract is
end entity;


---- test bench 1 for the core logic 


architecture tb of tb_msdf_mul_core_seq_r2_contract is

  constant CLK_PERIOD : time := 10 ns;

  constant N_OUT_DIGITS_TB : integer := 16;
  constant DELTA_TB        : integer := ONLINE_DELAY_MUL; -- should be 3

  -- Total accepted steps required to observe N_OUT_DIGITS outputs:
  -- δ init steps (no output) + N_OUT_DIGITS output steps
  constant TOTAL_ACCEPT_STEPS : integer := DELTA_TB + N_OUT_DIGITS_TB;

  constant MAX_CYCLES : integer := 200000;

  signal clk   : std_logic := '0';
  signal rst_n : std_logic := '0';

  signal ce       : std_logic := '0';
  signal in_valid : std_logic := '0';

  signal x_digit_in : sd_digit_t := SD_ZERO;
  signal y_digit_in : sd_digit_t := SD_ZERO;

  signal p_digit_out : sd_digit_t;
  signal out_valid   : std_logic;

  -- simple deterministic PRNG (same style you use elsewhere)
  function next_seed(s : integer) return integer is
  begin
    return (s * 17 + 5) mod 65521;
  end function;

  function rnd_digit(s : integer) return sd_digit_t is
    variable r : integer;
  begin
    r := s mod 3;
    if r = 0 then
      return SD_NEG1;
    elsif r = 1 then
      return SD_ZERO;
    else
      return SD_POS1;
    end if;
  end function;

begin

  clk <= not clk after CLK_PERIOD/2;

  dut : entity work.new_msdf_core_seq_r2_dbg_clean
    port map (
      clk         => clk,
      rst_n       => rst_n,
      ce          => ce,
      x_digit_in  => x_digit_in,
      y_digit_in  => y_digit_in,
      in_valid    => in_valid,
      p_digit_out => p_digit_out,
      out_valid   => out_valid
    );

  stim : process
    variable seed : integer := 11;

    -- scoreboard
    variable cyc            : integer := 0;
    variable acc_steps      : integer := 0; -- accepted steps seen so far (at rising edge)
    variable out_pulses     : integer := 0; -- number of out_valid=1 cycles that are accepted+post-init
    variable prev_p         : sd_digit_t := SD_ZERO;

    -- sampled step condition at the clock edge
    variable step_now       : boolean;
    variable exp_out_valid  : std_logic;

    -- mode control
    type mode_t is (NO_STALL, RAND_CE_STALL, RAND_CE_AND_IV_STALL);
    variable mode : mode_t;

    procedure tick_rise is
    begin
      wait until rising_edge(clk);
      wait for 1 ns; -- observe registered outputs safely
    end procedure;

    procedure tick_fall is
    begin
      wait until falling_edge(clk);
      wait for 0 ns;
    end procedure;

    procedure do_reset is
    begin
      -- drive controls safely at falling edge
      tick_fall;
      rst_n     <= '0';
      ce        <= '0';
      in_valid  <= '0';
      x_digit_in <= SD_ZERO;
      y_digit_in <= SD_ZERO;

      tick_rise;
      tick_rise;

      tick_fall;
      rst_n <= '1';

      tick_rise;

      acc_steps  := 0;
      out_pulses := 0;
      prev_p     := SD_ZERO;
    end procedure;

    procedure drive_one_cycle(m : mode_t) is
      variable ce_n  : std_logic;
      variable iv_n  : std_logic;
    begin
      -- choose next values on FALLING edge so they are stable for next RISING edge
      tick_fall;

      -- default: once we've delivered enough accepted steps, stop driving in_valid
      if acc_steps >= TOTAL_ACCEPT_STEPS then
        ce_n := '1';
        iv_n := '0';
      else
        seed := next_seed(seed);

        case m is
          when NO_STALL =>
            ce_n := '1';
            iv_n := '1';

          when RAND_CE_STALL =>
            -- stall via ce only, keep in_valid asserted
            if (seed mod 7) = 0 then ce_n := '0'; else ce_n := '1'; end if;
            iv_n := '1';

          when RAND_CE_AND_IV_STALL =>
            -- stall via both ce and in_valid
            if (seed mod 7) = 0 then ce_n := '0'; else ce_n := '1'; end if;
            seed := next_seed(seed);
            if (seed mod 5) = 0 then iv_n := '0'; else iv_n := '1'; end if;
        end case;
      end if;

      -- update inputs too (only meaningful when accepted)
      seed := next_seed(seed);
      x_digit_in <= rnd_digit(seed);
      seed := next_seed(seed);
      y_digit_in <= rnd_digit(seed);

      ce       <= ce_n;
      in_valid <= iv_n;

      -- now observe on the next rising edge
      tick_rise;

      -- compute whether this cycle was an accepted step
      step_now := (ce = '1') and (in_valid = '1');

      -- expected out_valid:
      -- - must be 0 if not a step
      -- - must be 0 for first δ accepted steps (init)
      -- - must be 1 for every accepted step after init
      if not step_now then
        exp_out_valid := '0';
      else
        if acc_steps < DELTA_TB then
          exp_out_valid := '0';
        else
          exp_out_valid := '1';
        end if;
      end if;

      -- check out_valid contract
      assert out_valid = exp_out_valid
        report "TB ERROR: out_valid contract violated. " &
               "acc_steps(before)=" & integer'image(acc_steps) &
               " ce=" & std_logic'image(ce) &
               " in_valid=" & std_logic'image(in_valid) &
               " out_valid=" & std_logic'image(out_valid) &
               " exp=" & std_logic'image(exp_out_valid)
        severity error;

      -- check hold behavior: if out_valid=0, p_digit_out must not change
      if out_valid = '0' then
        assert p_digit_out = prev_p
          report "TB ERROR: p_digit_out changed while out_valid=0 (should hold). " &
                 "prev=" & integer'image(to_integer(prev_p)) &
                 " now="  & integer'image(to_integer(p_digit_out))
          severity error;
      else
        -- when valid, digit must be legal
        assert is_valid_sd_digit(p_digit_out)
          report "TB ERROR: illegal p_digit_out encoding when out_valid=1"
          severity error;
      end if;

      -- update counters after checks (acc_steps refers to 'before' this accepted step)
      if step_now then
        acc_steps := acc_steps + 1;
      end if;

      if out_valid = '1' then
        out_pulses := out_pulses + 1;
      end if;

      prev_p := p_digit_out;
      cyc := cyc + 1;

    end procedure;

    procedure run_mode(m : mode_t; label_s : string) is
    begin
      report "========================================" severity note;
      report "CORE CONTRACT TEST: " & label_s severity note;
      report "========================================" severity note;

      do_reset;

      cyc := 0;
      while (out_pulses < N_OUT_DIGITS_TB) loop
        drive_one_cycle(m);

        if cyc > MAX_CYCLES then
          assert false
            report "TB ERROR: watchdog. Never reached expected output pulses. " &
                   "out_pulses=" & integer'image(out_pulses) &
                   " acc_steps=" & integer'image(acc_steps)
            severity failure;
        end if;
      end loop;

      -- final strong checks
      assert out_pulses = N_OUT_DIGITS_TB
        report "TB ERROR: wrong number of output pulses. got=" &
               integer'image(out_pulses) & " exp=" & integer'image(N_OUT_DIGITS_TB)
        severity error;

      assert acc_steps = TOTAL_ACCEPT_STEPS
        report "TB ERROR: wrong number of accepted steps for this run. got=" &
               integer'image(acc_steps) & " exp=" & integer'image(TOTAL_ACCEPT_STEPS)
        severity error;

      report "PASS: " & label_s &
             " out_pulses=" & integer'image(out_pulses) &
             " acc_steps="  & integer'image(acc_steps) severity note;
    end procedure;

  begin
    run_mode(NO_STALL,            "NO_STALL (ce=1, in_valid=1)");
    run_mode(RAND_CE_STALL,       "RAND_CE_STALL (ce random, in_valid=1)");
    run_mode(RAND_CE_AND_IV_STALL,"RAND_CE_AND_IV_STALL (ce+in_valid random)");

    report "TB PASSED: msdf_mul_core_seq_r2 contract holds (δ-init + 1 valid per accepted step)." severity note;
    wait;
  end process;

end architecture;
