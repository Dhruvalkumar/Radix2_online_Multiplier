-- ============================================================
-- tb_msdf_mac_r2_v1_longrun_v2.vhd
--
-- Long-run stress TB for msdf_mac_r2_v1
-- Works with the CLEAN MAC contract:
--   - start is accepted on a clock edge when (start=1 & ready=1)
--   - after accept, we expect exactly one acc_valid pulse later
--
-- Stress:
--   - start spam (random start every cycle)
--   - but we only ACCEPT when ready=1 and not waiting_for_valid
--   - random operands per accepted op
--
-- Checks:
--   - no deadlock (watchdogs)
--   - acc_valid appears only when expected
--   - |acc_out - ref| <= ops_done * 2  (conservative bound)
-- ============================================================

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

entity tb_msdf_mac_r2_v1_longrun_v2 is
end entity;

architecture tb of tb_msdf_mac_r2_v1_longrun_v2 is

  constant CLK_PERIOD : time := 10 ns;

  constant OUT_DIGITS_C : integer := 24;
  constant FIFO_DEPTH_C : integer := 32;
  constant CA_BITS_C    : integer := 28;

  constant NUM_SEQS_C     : integer := 200;
  constant MACS_PER_SEQ_C : integer := 256;

  constant PROD_BOUND_PER_OP_C : integer := 2;

  constant START_WAIT_LIMIT_C : integer := 200000;
  constant OP_WAIT_LIMIT_C    : integer := 600000;
  constant SEQ_WAIT_LIMIT_C   : integer := 20000000;

  signal clk   : std_logic := '0';
  signal rst_n : std_logic := '0';
  signal ce    : std_logic := '1';

  signal start     : std_logic := '0';
  signal acc_clear : std_logic := '0';
  signal acc_load  : std_logic := '0';
  signal acc_in    : signed(W_TOTAL_BITS-1 downto 0) := (others => '0');

  signal x_in : w_fixed_t := W_ZERO;
  signal y_in : w_fixed_t := W_ZERO;

  signal ready : std_logic;
  signal busy  : std_logic;

  signal acc_out   : signed(W_TOTAL_BITS+16-1 downto 0);
  signal acc_valid : std_logic;
  signal ovf       : std_logic;

begin

  clk <= not clk after CLK_PERIOD/2;

  uut : entity work.msdf_mac_r2_v1
    generic map (
      OUT_DIGITS_G     => OUT_DIGITS_C,
      FIFO_DEPTH_G     => FIFO_DEPTH_C,
      RECON_CA_BITS_G  => CA_BITS_C,
      ACC_EXTRA_BITS_G => 16,
      SATURATE_G       => true
    )
    port map (
      clk   => clk,
      rst_n => rst_n,
      ce    => ce,

      start     => start,
      acc_clear => acc_clear,
      acc_load  => acc_load,
      acc_in    => acc_in,

      x_in => x_in,
      y_in => y_in,

      ready => ready,
      busy  => busy,

      acc_out       => acc_out,
      acc_valid     => acc_valid,
      overflow_flag => ovf
    );

  stim : process
    variable seed : integer := 1234567;

    function next_seed(s : integer) return integer is
      variable t : integer;
    begin
      t := (s * 1103515245 + 12345) mod 2147483647;
      if t < 0 then t := -t; end if;
      return t;
    end function;

    function abs_i(v : integer) return integer is
    begin
      if v < 0 then return -v; else return v; end if;
    end function;

    function clamp_int(v : integer) return integer is
      constant ONE_I : integer := 2**W_FRAC_BITS;
      constant LO_I  : integer := -ONE_I + 1;
      constant HI_I  : integer :=  ONE_I - 1;
    begin
      if v < LO_I then return LO_I;
      elsif v > HI_I then return HI_I;
      else return v;
      end if;
    end function;

    function seed_to_wfixed(s : integer) return w_fixed_t is
      constant ONE_I : integer := 2**W_FRAC_BITS;
      constant LIM   : integer := (ONE_I * 9) / 10;  -- ~0.9
      variable r     : integer;
      variable v     : integer;
    begin
      r := s mod (2*LIM);
      v := r - LIM;
      return to_signed(v, W_TOTAL_BITS);
    end function;

    procedure tick is
    begin
      wait until rising_edge(clk);
      wait for 1 ns;
    end procedure;

    procedure reset_all is
    begin
      rst_n     <= '0';
      ce        <= '1';
      start     <= '0';
      acc_clear <= '0';
      acc_load  <= '0';
      acc_in    <= (others => '0');
      x_in      <= W_ZERO;
      y_in      <= W_ZERO;
      tick; tick;
      rst_n <= '1';
      tick;
    end procedure;

    procedure wait_ready(constant label_s : in string) is
      variable w : integer := 0;
    begin
      while ready /= '1' loop
        tick;
        w := w + 1;
        if w > START_WAIT_LIMIT_C then
          assert false report "TB ERROR: timeout waiting ready in " & label_s severity failure;
        end if;
      end loop;
    end procedure;

    procedure run_seq(seq_idx : integer) is
      constant ONE_I : integer := 2**W_FRAC_BITS;

      variable ops_started : integer := 0;
      variable ops_done    : integer := 0;

      variable ref_acc  : integer := 0;
      variable out_i    : integer := 0;
      variable diff_i   : integer := 0;
      variable bound_i  : integer := 0;

      variable cycles_seq : integer := 0;

      variable start_v : std_logic;
      variable accept_start : boolean;
      variable waiting_for_valid : boolean := false;

      variable xv : w_fixed_t;
      variable yv : w_fixed_t;

      variable x_ci : integer;
      variable y_ci : integer;
      variable prod_ref : integer;

      variable per_op_cycles : integer := 0;
    begin
      -- clear accumulator
      acc_clear <= '1';
      tick;
      acc_clear <= '0';

      wait_ready("SEQ_" & integer'image(seq_idx));

      ops_started := 0;
      ops_done    := 0;
      ref_acc     := 0;
      waiting_for_valid := false;
      per_op_cycles := 0;

      while ops_done < MACS_PER_SEQ_C loop
        cycles_seq := cycles_seq + 1;
        if cycles_seq > SEQ_WAIT_LIMIT_C then
          assert false report "TB ERROR: SEQ watchdog timeout seq=" & integer'image(seq_idx) severity failure;
        end if;

        -- start spam (random)
        start_v := '0';
        seed := next_seed(seed);
        if (seed mod 3) = 0 then
          start_v := '1';
        end if;
        start <= start_v;

        -- Only accept a new op if we're not already waiting for completion
        accept_start := (start_v = '1') and (ready = '1') and (not waiting_for_valid) and
                        (ops_started < MACS_PER_SEQ_C);

        if accept_start then
          seed := next_seed(seed); xv := seed_to_wfixed(seed);
          seed := next_seed(seed); yv := seed_to_wfixed(seed);

          x_in <= xv;
          y_in <= yv;

          x_ci := clamp_int(to_integer(xv));
          y_ci := clamp_int(to_integer(yv));
          prod_ref := (x_ci * y_ci) / ONE_I;
          ref_acc := ref_acc + prod_ref;

          ops_started := ops_started + 1;
          waiting_for_valid := true;
          per_op_cycles := 0;
        end if;

        tick;

        -- acc_valid must only happen when we are expecting it
        if (acc_valid = '1') and (not waiting_for_valid) then
          assert false report "TB ERROR: unexpected acc_valid (spurious pulse)"
            severity failure;
        end if;

        if waiting_for_valid then
          per_op_cycles := per_op_cycles + 1;
          if per_op_cycles > OP_WAIT_LIMIT_C then
            assert false report "TB ERROR: op watchdog timeout seq=" &
              integer'image(seq_idx) & " op_started=" & integer'image(ops_started)
              severity failure;
          end if;

          if acc_valid = '1' then
            ops_done := ops_done + 1;
            waiting_for_valid := false;

            out_i  := to_integer(acc_out);
            diff_i := abs_i(out_i - ref_acc);
            bound_i := ops_done * PROD_BOUND_PER_OP_C;

            assert diff_i <= bound_i
              report "TB ERROR: ACC mismatch seq=" & integer'image(seq_idx) &
                     " op=" & integer'image(ops_done) &
                     " out=" & integer'image(out_i) &
                     " ref=" & integer'image(ref_acc) &
                     " diff=" & integer'image(diff_i) &
                     " bound=" & integer'image(bound_i)
              severity failure;
          end if;
        end if;

      end loop;

      report "PASS SEQ " & integer'image(seq_idx) &
             " ops=" & integer'image(ops_done) &
             " final_out=" & integer'image(to_integer(acc_out)) &
             " final_ref=" & integer'image(ref_acc) &
             " ovf=" & std_logic'image(ovf)
        severity note;
    end procedure;

  begin
    report "========================================" severity note;
    report "MAC LONGRUN TB START (v2): msdf_mac_r2_v1" severity note;
    report "NUM_SEQS=" & integer'image(NUM_SEQS_C) &
           " MACS_PER_SEQ=" & integer'image(MACS_PER_SEQ_C)
      severity note;
    report "========================================" severity note;

    reset_all;

    for s in 1 to NUM_SEQS_C loop
      run_seq(s);

      if (s mod 10) = 0 then
        report "PROGRESS: completed seq " & integer'image(s) & "/" & integer'image(NUM_SEQS_C)
          severity note;
      end if;
    end loop;

    report "TB PASSED: MAC long-run stress OK (no deadlocks, bound holds)." severity note;
    wait;
  end process;

end architecture;
