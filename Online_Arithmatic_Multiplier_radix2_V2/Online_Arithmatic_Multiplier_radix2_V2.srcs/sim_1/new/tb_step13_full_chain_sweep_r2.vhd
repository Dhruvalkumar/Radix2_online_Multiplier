

--- this test bench is underprocess please avoid this at a time and refer the other step13 for the testing 

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

entity tb_step13_full_chain_sweep_r2 is
end entity;

architecture tb of tb_step13_full_chain_sweep_r2 is

  constant CLK_PERIOD   : time    := 10 ns;

  constant OUT_DIGITS_C : integer := 24;
  constant IN_DIGITS_C  : integer := OUT_DIGITS_C + ONLINE_DELAY_MUL;  -- OUT + δ

  constant FIFO_DEPTH_C : integer := 32;
  constant BOUND_C      : integer := 2;  -- LSBs in w_fixed scaling (2^W_FRAC_BITS)

  signal clk   : std_logic := '0';
  signal rst_n : std_logic := '0';
  signal ce    : std_logic := '1';

  --------------------------------------------------------------------------
  -- X generator
  --------------------------------------------------------------------------
  signal start_x : std_logic := '0';
  signal adv_x   : std_logic := '0';
  signal x_in    : w_fixed_t := (others => '0');
  signal x_digit : sd_digit_t;
  signal x_valid : std_logic;
  signal x_done  : std_logic;
  signal x_busy  : std_logic;

  --------------------------------------------------------------------------
  -- Y generator
  --------------------------------------------------------------------------
  signal start_y : std_logic := '0';
  signal adv_y   : std_logic := '0';
  signal y_in    : w_fixed_t := (others => '0');
  signal y_digit : sd_digit_t;
  signal y_valid : std_logic;
  signal y_done  : std_logic;
  signal y_busy  : std_logic;

  --------------------------------------------------------------------------
  -- HOLD adapters: keep digit until FIFO accepts
  --------------------------------------------------------------------------
  signal x_hold_valid : std_logic := '0';
  signal y_hold_valid : std_logic := '0';
  signal x_hold_digit : sd_digit_t := SD_ZERO;
  signal y_hold_digit : sd_digit_t := SD_ZERO;

  --------------------------------------------------------------------------
  -- X FIFO
  --------------------------------------------------------------------------
  signal x_push    : std_logic := '0';
  signal x_pop     : std_logic := '0';
  signal x_dout    : sd_digit_t;
  signal x_empty   : std_logic;
  signal x_full    : std_logic;
  signal x_count   : integer range 0 to FIFO_DEPTH_C;
  signal x_push_ok : std_logic;
  signal x_pop_ok  : std_logic;

  --------------------------------------------------------------------------
  -- Y FIFO
  --------------------------------------------------------------------------
  signal y_push    : std_logic := '0';
  signal y_pop     : std_logic := '0';
  signal y_dout    : sd_digit_t;
  signal y_empty   : std_logic;
  signal y_full    : std_logic;
  signal y_count   : integer range 0 to FIFO_DEPTH_C;
  signal y_push_ok : std_logic;
  signal y_pop_ok  : std_logic;

  --------------------------------------------------------------------------
  -- Multiplier
  --------------------------------------------------------------------------
  signal mul_in_valid : std_logic := '0';
  signal p_digit      : sd_digit_t;
  signal p_valid      : std_logic;

  signal dbg_w_reg     : w_fixed_t;
  signal dbg_w_next    : w_fixed_t;
  signal dbg_h1_term   : w_fixed_t;
  signal dbg_v_term    : v_fixed_t;
  signal dbg_v_hat     : v_hat_t;
  signal dbg_p_raw     : sd_digit_t;
  signal dbg_init_mode : std_logic;

  --------------------------------------------------------------------------
  -- Reconstructor
  --------------------------------------------------------------------------
  signal recon_start : std_logic := '0';
  signal recon_out   : w_fixed_t;
  signal recon_out_v : std_logic;
  signal recon_len   : integer range 0 to OUT_DIGITS_C;

  --------------------------------------------------------------------------
  -- Stall knobs
  --------------------------------------------------------------------------
  signal allow_adv_x  : std_logic := '1';
  signal allow_adv_y  : std_logic := '1';
  signal allow_popmul : std_logic := '1';

  signal pop_mul : std_logic;

begin

  clk <= not clk after CLK_PERIOD/2;

  --------------------------------------------------------------------------
  -- Generators
  --------------------------------------------------------------------------
  u_gen_x : entity work.sfix_to_msdf2_stream_r2
    generic map ( N_DIGITS => IN_DIGITS_C )
    port map (
      clk       => clk,
      rst_n     => rst_n,
      ce        => ce,
      start     => start_x,
      advance   => adv_x,
      x_in      => x_in,
      digit_out => x_digit,
      valid     => x_valid,
      done      => x_done,
      busy      => x_busy
    );

  u_gen_y : entity work.sfix_to_msdf2_stream_r2
    generic map ( N_DIGITS => IN_DIGITS_C )
    port map (
      clk       => clk,
      rst_n     => rst_n,
      ce        => ce,
      start     => start_y,
      advance   => adv_y,
      x_in      => y_in,
      digit_out => y_digit,
      valid     => y_valid,
      done      => y_done,
      busy      => y_busy
    );

  --------------------------------------------------------------------------
  -- FIFOs
  --------------------------------------------------------------------------
  u_fifo_x : entity work.sd_digit_fifo_r2
    generic map ( DEPTH => FIFO_DEPTH_C )
    port map (
      clk     => clk,
      rst_n   => rst_n,
      ce      => ce,
      push    => x_push,
      din     => x_hold_digit,
      pop     => x_pop,
      dout    => x_dout,
      empty   => x_empty,
      full    => x_full,
      count   => x_count,
      push_ok => x_push_ok,
      pop_ok  => x_pop_ok
    );

  u_fifo_y : entity work.sd_digit_fifo_r2
    generic map ( DEPTH => FIFO_DEPTH_C )
    port map (
      clk     => clk,
      rst_n   => rst_n,
      ce      => ce,
      push    => y_push,
      din     => y_hold_digit,
      pop     => y_pop,
      dout    => y_dout,
      empty   => y_empty,
      full    => y_full,
      count   => y_count,
      push_ok => y_push_ok,
      pop_ok  => y_pop_ok
    );

  --------------------------------------------------------------------------
  -- Hold adapters: push is LEVEL (held) until accepted
  --------------------------------------------------------------------------
  x_push <= x_hold_valid;
  y_push <= y_hold_valid;

  process(clk)
  begin
    if rising_edge(clk) then
      if rst_n = '0' then
        x_hold_valid <= '0';
        y_hold_valid <= '0';
        x_hold_digit <= SD_ZERO;
        y_hold_digit <= SD_ZERO;
      else
        -- capture generator pulse into hold register
        if x_valid = '1' then
          assert x_hold_valid = '0'
            report "STEP13 TB ERROR: X generator produced digit while previous is still pending (hold_valid=1)"
            severity failure;
          x_hold_digit <= x_digit;
          x_hold_valid <= '1';
        end if;

        if y_valid = '1' then
          assert y_hold_valid = '0'
            report "STEP13 TB ERROR: Y generator produced digit while previous is still pending (hold_valid=1)"
            severity failure;
          y_hold_digit <= y_digit;
          y_hold_valid <= '1';
        end if;

        -- clear hold when FIFO accepts
        if x_push_ok = '1' then
          x_hold_valid <= '0';
        end if;
        if y_push_ok = '1' then
          y_hold_valid <= '0';
        end if;
      end if;
    end if;
  end process;

  --------------------------------------------------------------------------
  -- Advance rule (CE gated): step generator only when no pending digit
  --------------------------------------------------------------------------
  adv_x <= '1' when (ce = '1') and (allow_adv_x = '1') and (x_busy = '1') and (x_hold_valid = '0') and (x_full = '0') else '0';
  adv_y <= '1' when (ce = '1') and (allow_adv_y = '1') and (y_busy = '1') and (y_hold_valid = '0') and (y_full = '0') else '0';

  --------------------------------------------------------------------------
  -- Pop rule: multiplier consumes only when both FIFOs have data (CE gated)
  --------------------------------------------------------------------------
  pop_mul <= '1' when (ce = '1') and (allow_popmul = '1') and (x_empty = '0') and (y_empty = '0') else '0';

  x_pop <= pop_mul;
  y_pop <= pop_mul;
  mul_in_valid <= pop_mul;

  --------------------------------------------------------------------------
  -- Multiplier core (unchanged)
  --------------------------------------------------------------------------
  u_mul : entity work.new_msdf_core_seq_r2_dbg_clean
    port map (
      clk          => clk,
      rst_n        => rst_n,
      ce           => ce,
      x_digit_in   => x_dout,
      y_digit_in   => y_dout,
      in_valid     => mul_in_valid,
      p_digit_out  => p_digit,
      out_valid    => p_valid,

      dbg_w_reg     => dbg_w_reg,
      dbg_w_next    => dbg_w_next,
      dbg_h1_term   => dbg_h1_term,
      dbg_v_term    => dbg_v_term,
      dbg_v_hat     => dbg_v_hat,
      dbg_p_raw     => dbg_p_raw,
      dbg_init_mode => dbg_init_mode
    );

  --------------------------------------------------------------------------
  -- Reconstructor
  --------------------------------------------------------------------------
  u_recon : entity work.msdf_mul_otfc_recon_r2
    generic map (
      CA_BITS    => 28,
      MAX_DIGITS => OUT_DIGITS_C
    )
    port map (
      clk         => clk,
      rst_n       => rst_n,
      ce          => ce,
      start       => recon_start,
      in_valid    => p_valid,
      d_in        => p_digit,
      recon_out   => recon_out,
      out_valid   => recon_out_v,
      digit_count => recon_len
    );

  --------------------------------------------------------------------------
  -- TB stimulus
  --------------------------------------------------------------------------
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
      constant LIM   : integer := ONE_I - 64;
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
      rst_n       <= '0';
      ce          <= '1';
      start_x     <= '0';
      start_y     <= '0';
      recon_start <= '0';
      allow_adv_x <= '1';
      allow_adv_y <= '1';
      allow_popmul<= '1';
      x_in        <= W_ZERO;
      y_in        <= W_ZERO;
      tick; tick;
      rst_n <= '1';
      tick;
    end procedure;

    procedure run_case(xv : w_fixed_t; yv : w_fixed_t; constant label_s : in string) is
      variable cycles      : integer := 0;
      variable cycle_limit : integer := 2500000;

      variable x_push_cnt   : integer := 0;
      variable y_push_cnt   : integer := 0;
      variable mul_step_cnt : integer := 0;
      variable p_out_cnt    : integer := 0;

      variable last_recon_i : integer := 0;

      variable x_ci   : integer;
      variable y_ci   : integer;
      variable ref_i  : integer;
      variable out_i  : integer;
      variable diff_i : integer;

      constant ONE_I : integer := 2**W_FRAC_BITS;

      variable done_all : boolean;

      variable ce_stall_rem : integer := 0;
      variable burst_len    : integer;
      variable warmup       : integer := 8;

      -- state snapshots for ce=0 stability checks
      variable prev_x_count   : integer;
      variable prev_y_count   : integer;
      variable prev_x_busy    : std_logic;
      variable prev_y_busy    : std_logic;
      variable prev_recon_len : integer;
      variable prev_w_reg     : integer;

    begin
      reset_all;

      x_in <= xv;
      y_in <= yv;

      -- start with CE=1 for reliable start pulse
      ce <= '1';
      start_x     <= '1';
      start_y     <= '1';
      recon_start <= '1';
      tick;
      start_x     <= '0';
      start_y     <= '0';
      recon_start <= '0';

      loop
        cycles := cycles + 1;
        if cycles > cycle_limit then
          report "STEP13 TIMEOUT SNAPSHOT " & label_s &
                 " x_push_cnt=" & integer'image(x_push_cnt) &
                 " y_push_cnt=" & integer'image(y_push_cnt) &
                 " mul_steps="  & integer'image(mul_step_cnt) &
                 " p_out="      & integer'image(p_out_cnt) &
                 " recon_len="  & integer'image(recon_len) &
                 " x_cnt="      & integer'image(x_count) &
                 " y_cnt="      & integer'image(y_count) &
                 " x_busy="     & std_logic'image(x_busy) &
                 " y_busy="     & std_logic'image(y_busy) &
                 " init="       & std_logic'image(dbg_init_mode)
            severity error;
          assert false report "STEP13 TB ERROR: timeout in " & label_s severity failure;
        end if;

        -- CE stalls: bursts 2..20 cycles (after warmup)
        if warmup > 0 then
          ce <= '1';
          warmup := warmup - 1;
          ce_stall_rem := 0;
        else
          if ce_stall_rem > 0 then
            ce <= '0';
            ce_stall_rem := ce_stall_rem - 1;
          else
            seed := next_seed(seed);
            if (seed mod 12) = 0 then
              burst_len := 2 + (seed mod 19); -- 2..20
              ce_stall_rem := burst_len;
              ce <= '0';
              ce_stall_rem := ce_stall_rem - 1;
            else
              ce <= '1';
            end if;
          end if;
        end if;

        -- independent backpressure knobs
        seed := next_seed(seed);
        if (seed mod 3) = 0 then allow_adv_x <= '0'; else allow_adv_x <= '1'; end if;

        seed := next_seed(seed);
        if (seed mod 3) = 0 then allow_adv_y <= '0'; else allow_adv_y <= '1'; end if;

        seed := next_seed(seed);
        if (seed mod 3) = 0 then allow_popmul <= '0'; else allow_popmul <= '1'; end if;

        -- snapshots before tick
        prev_x_count   := x_count;
        prev_y_count   := y_count;
        prev_x_busy    := x_busy;
        prev_y_busy    := y_busy;
        prev_recon_len := recon_len;
        prev_w_reg     := to_integer(dbg_w_reg);

        tick;

        -- CE=0 invariants
        if ce = '0' then
          assert x_push_ok = '0' and y_push_ok = '0' and x_pop_ok = '0' and y_pop_ok = '0'
            report "STEP13 TB ERROR: FIFO ok pulse while ce=0 in " & label_s
            severity failure;

          assert p_valid = '0' and recon_out_v = '0'
            report "STEP13 TB ERROR: output valid pulse while ce=0 in " & label_s
            severity failure;

          assert x_count = prev_x_count and y_count = prev_y_count
            report "STEP13 TB ERROR: FIFO count changed while ce=0 in " & label_s
            severity failure;

          assert x_busy = prev_x_busy and y_busy = prev_y_busy
            report "STEP13 TB ERROR: generator busy changed while ce=0 in " & label_s
            severity failure;

          assert recon_len = prev_recon_len
            report "STEP13 TB ERROR: recon_len changed while ce=0 in " & label_s
            severity failure;

          assert to_integer(dbg_w_reg) = prev_w_reg
            report "STEP13 TB ERROR: W_reg changed while ce=0 in " & label_s
            severity failure;
        end if;

        -- counters
        if x_push_ok = '1' then x_push_cnt := x_push_cnt + 1; end if;
        if y_push_ok = '1' then y_push_cnt := y_push_cnt + 1; end if;

        if (x_pop_ok = '1') or (y_pop_ok = '1') then
          assert x_pop_ok = y_pop_ok
            report "STEP13 TB ERROR: pop_ok mismatch X vs Y in " & label_s
            severity failure;
        end if;

        if (x_pop_ok = '1') and (y_pop_ok = '1') then
          mul_step_cnt := mul_step_cnt + 1;
        end if;

        if p_valid = '1' then
          p_out_cnt := p_out_cnt + 1;
        end if;

        if recon_out_v = '1' then
          last_recon_i := to_integer(recon_out);
        end if;

        assert p_out_cnt <= OUT_DIGITS_C
          report "STEP13 TB ERROR: core produced > OUT digits " & label_s &
                 " p_out_cnt=" & integer'image(p_out_cnt)
          severity failure;

        done_all :=
          (x_push_cnt   = IN_DIGITS_C) and
          (y_push_cnt   = IN_DIGITS_C) and
          (mul_step_cnt = IN_DIGITS_C) and
          (recon_len    = OUT_DIGITS_C) and
          (p_out_cnt    = OUT_DIGITS_C) and
          (x_empty      = '1') and
          (y_empty      = '1');

        exit when done_all;
      end loop;

      x_ci  := clamp_int(to_integer(xv));
      y_ci  := clamp_int(to_integer(yv));
      ref_i := (x_ci * y_ci) / ONE_I;

      out_i  := last_recon_i;
      diff_i := abs_i(out_i - ref_i);

      assert diff_i <= BOUND_C
        report "STEP13 TB ERROR: numeric mismatch " & label_s &
               " out=" & integer'image(out_i) &
               " ref=" & integer'image(ref_i) &
               " diff=" & integer'image(diff_i) &
               " bound=" & integer'image(BOUND_C)
        severity failure;

      report "PASS STEP13: " & label_s &
             " OUT=" & integer'image(OUT_DIGITS_C) &
             " IN="  & integer'image(IN_DIGITS_C) &
             " out=" & integer'image(out_i) &
             " ref=" & integer'image(ref_i) &
             " diff=" & integer'image(diff_i)
        severity note;

      ce <= '1';
      allow_adv_x <= '1';
      allow_adv_y <= '1';
      allow_popmul<= '1';
      tick;
    end procedure;

    variable xv_v : w_fixed_t;
    variable yv_v : w_fixed_t;

  begin
    report "========================================" severity note;
    report "STEP13 FULL-CHAIN WITH CE STALL BURSTS START (HOLD-ADAPTER)" severity note;
    report "OUT=" & integer'image(OUT_DIGITS_C) &
           " IN=" & integer'image(IN_DIGITS_C) &
           " DELTA=" & integer'image(ONLINE_DELAY_MUL)
      severity note;
    report "CE stalls: random bursts length 2..20 cycles" severity note;
    report "========================================" severity note;

    run_case(to_signed(0, W_TOTAL_BITS), to_signed(0, W_TOTAL_BITS), "DIR_0x0");
    run_case(to_signed( 2**(W_FRAC_BITS-1), W_TOTAL_BITS), to_signed( 2**(W_FRAC_BITS-1), W_TOTAL_BITS), "DIR_0p5x0p5");
    run_case(to_signed(-2**(W_FRAC_BITS-1), W_TOTAL_BITS), to_signed( 2**(W_FRAC_BITS-1), W_TOTAL_BITS), "DIR_-0p5x0p5");

    for i in 1 to 500 loop
      seed := next_seed(seed);
      xv_v := seed_to_wfixed(seed);
      seed := next_seed(seed);
      yv_v := seed_to_wfixed(seed);
      run_case(xv_v, yv_v, "RAND_" & integer'image(i));
    end loop;

    report "TB PASSED: STEP13 full-chain CE stall torture OK (HOLD-ADAPTER)" severity note;
    wait;
  end process;

end architecture;
