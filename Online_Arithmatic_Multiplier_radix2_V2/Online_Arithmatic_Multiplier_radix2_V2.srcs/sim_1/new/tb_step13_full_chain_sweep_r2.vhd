library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

entity tb_step13_full_chain_sweep_r2 is
end entity;

architecture tb of tb_step13_full_chain_sweep_r2 is

  constant CLK_PERIOD : time := 10 ns;

  constant DELTA_C   : integer := ONLINE_DELAY_MUL;

  constant MAX_OUT_C : integer := 32;
  constant MAX_IN_C  : integer := MAX_OUT_C + DELTA_C; -- 35 when δ=3

  constant FIFO_PHYS_DEPTH_C : integer := 64;

  constant BOUND_C : integer := 2;

  constant CASES_PER_CFG       : integer := 30;
  constant MAX_CYCLES_PER_CASE : integer := 900000;

  signal clk   : std_logic := '0';
  signal rst_n : std_logic := '0';
  signal ce    : std_logic := '1';

  signal cfg_out_digits_s : integer range 1 to MAX_OUT_C := 24;
  signal cfg_in_digits_s  : integer range 1 to MAX_IN_C  := 24 + DELTA_C;
  signal cfg_fifo_eff_s   : integer range 1 to FIFO_PHYS_DEPTH_C := 24;

  -- X generator
  signal start_x : std_logic := '0';
  signal adv_x   : std_logic := '0';
  signal x_in    : w_fixed_t := (others => '0');
  signal x_digit : sd_digit_t;
  signal x_valid : std_logic;
  signal x_done  : std_logic;
  signal x_busy  : std_logic;

  -- Y generator
  signal start_y : std_logic := '0';
  signal adv_y   : std_logic := '0';
  signal y_in    : w_fixed_t := (others => '0');
  signal y_digit : sd_digit_t;
  signal y_valid : std_logic;
  signal y_done  : std_logic;
  signal y_busy  : std_logic;

  -- X FIFO
  signal x_push    : std_logic := '0';
  signal x_pop     : std_logic := '0';
  signal x_dout    : sd_digit_t;
  signal x_empty   : std_logic;
  signal x_full    : std_logic;
  signal x_count   : integer range 0 to FIFO_PHYS_DEPTH_C;
  signal x_push_ok : std_logic;
  signal x_pop_ok  : std_logic;

  -- Y FIFO
  signal y_push    : std_logic := '0';
  signal y_pop     : std_logic := '0';
  signal y_dout    : sd_digit_t;
  signal y_empty   : std_logic;
  signal y_full    : std_logic;
  signal y_count   : integer range 0 to FIFO_PHYS_DEPTH_C;
  signal y_push_ok : std_logic;
  signal y_pop_ok  : std_logic;

  -- Multiplier
  signal mul_in_valid : std_logic := '0';
  signal p_digit      : sd_digit_t;
  signal p_valid      : std_logic;

  -- Debug taps
  signal dbg_w_reg     : w_fixed_t;
  signal dbg_w_next    : w_fixed_t;
  signal dbg_h1_term   : w_fixed_t;
  signal dbg_v_term    : v_fixed_t;
  signal dbg_v_hat     : v_hat_t;
  signal dbg_p_raw     : sd_digit_t;
  signal dbg_init_mode : std_logic;

  -- Recon
  signal recon_start : std_logic := '0';
  signal recon_out   : w_fixed_t;
  signal recon_out_v : std_logic;
  signal recon_len   : integer range 0 to MAX_OUT_C;

  -- Stall knobs
  signal allow_adv_x  : std_logic := '1';
  signal allow_adv_y  : std_logic := '1';
  signal allow_popmul : std_logic := '1';

  -- Effective FIFO full flags (emulation)
  signal x_full_eff : std_logic;
  signal y_full_eff : std_logic;

  -- Pop control
  signal pop_mul      : std_logic;
  signal mul_can_step : std_logic;

  -- Counters
  signal x_push_cnt_s   : integer range 0 to MAX_IN_C := 0;
  signal y_push_cnt_s   : integer range 0 to MAX_IN_C := 0;
  signal mul_step_cnt_s : integer range 0 to MAX_IN_C := 0;
  signal p_out_cnt_s    : integer range 0 to MAX_OUT_C := 0;

  -- NEW: producer handshake signals (deadlock-proof, no duplicates)
  signal x_ready  : std_logic := '0';
  signal y_ready  : std_logic := '0';
  signal x_xfer   : std_logic := '0';
  signal y_xfer   : std_logic := '0';

begin

  clk <= not clk after CLK_PERIOD/2;

  --------------------------------------------------------------------------
  -- Generators at MAX_IN
  --------------------------------------------------------------------------
  u_gen_x : entity work.sfix_to_msdf2_stream_r2
    generic map ( N_DIGITS => MAX_IN_C )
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
    generic map ( N_DIGITS => MAX_IN_C )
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
  -- FIFOs (physical depth)
  --------------------------------------------------------------------------
  u_fifo_x : entity work.sd_digit_fifo_r2
    generic map ( DEPTH => FIFO_PHYS_DEPTH_C )
    port map (
      clk     => clk,
      rst_n   => rst_n,
      ce      => ce,
      push    => x_push,
      din     => x_digit,
      pop     => x_pop,
      dout    => x_dout,
      empty   => x_empty,
      full    => x_full,
      count   => x_count,
      push_ok => x_push_ok,
      pop_ok  => x_pop_ok
    );

  u_fifo_y : entity work.sd_digit_fifo_r2
    generic map ( DEPTH => FIFO_PHYS_DEPTH_C )
    port map (
      clk     => clk,
      rst_n   => rst_n,
      ce      => ce,
      push    => y_push,
      din     => y_digit,
      pop     => y_pop,
      dout    => y_dout,
      empty   => y_empty,
      full    => y_full,
      count   => y_count,
      push_ok => y_push_ok,
      pop_ok  => y_pop_ok
    );

  --------------------------------------------------------------------------
  -- Effective FIFO fullness (emulated)
  --------------------------------------------------------------------------
  x_full_eff <= '1' when (x_count >= cfg_fifo_eff_s) else '0';
  y_full_eff <= '1' when (y_count >= cfg_fifo_eff_s) else '0';

  --------------------------------------------------------------------------
  -- NEW Producer handshake (fixes both issues)
  --
  -- x_ready: TB is willing/able to accept a digit this cycle
  -- adv_x  : request generator to progress whenever TB is ready
  -- x_xfer : actual transfer (valid & ready)
  -- x_push : ONLY on transfer (prevents duplicates while stalled)
  --------------------------------------------------------------------------
  x_ready <= '1' when (rst_n = '1')
                  and (allow_adv_x = '1')
                  and (x_full_eff = '0')
                  and (x_push_cnt_s < cfg_in_digits_s)
            else '0';

  y_ready <= '1' when (rst_n = '1')
                  and (allow_adv_y = '1')
                  and (y_full_eff = '0')
                  and (y_push_cnt_s < cfg_in_digits_s)
            else '0';

  adv_x  <= x_ready;
  adv_y  <= y_ready;

  x_xfer <= '1' when (x_ready = '1') and (x_valid = '1')
                 and (x_full_eff = '0')
                 and (x_push_cnt_s < cfg_in_digits_s)
           else '0';

  y_xfer <= '1' when (y_ready = '1') and (y_valid = '1')
                 and (y_full_eff = '0')
                 and (y_push_cnt_s < cfg_in_digits_s)
           else '0';

  x_push <= x_xfer;
  y_push <= y_xfer;

  -- Killer assertions: physical FIFO must accept whenever we claim a transfer
  process(clk)
  begin
    if rising_edge(clk) then
      if rst_n = '1' then
        assert x_push_ok = x_push
          report "TB BUG: x_push_ok != x_push (unexpected FIFO backpressure or timing mismatch)"
          severity failure;

        assert y_push_ok = y_push
          report "TB BUG: y_push_ok != y_push (unexpected FIFO backpressure or timing mismatch)"
          severity failure;
      end if;
    end if;
  end process;

  --------------------------------------------------------------------------
  -- Pop rule: mul consumes only when both have data AND we still need steps
  --------------------------------------------------------------------------
  mul_can_step <= '1' when (mul_step_cnt_s < cfg_in_digits_s) else '0';

  pop_mul <= '1' when (allow_popmul = '1')
                   and (mul_can_step = '1')
                   and (x_empty = '0') and (y_empty = '0')
             else '0';

  x_pop <= pop_mul;
  y_pop <= pop_mul;
  mul_in_valid <= pop_mul;

  --------------------------------------------------------------------------
  -- Multiplier core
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
  -- Recon (MAX_OUT)
  --------------------------------------------------------------------------
  u_recon : entity work.msdf_mul_otfc_recon_r2
    generic map (
      CA_BITS    => 28,
      MAX_DIGITS => MAX_OUT_C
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
  -- Monitor: REQUIRED contracts only (dbg_init_mode is debug)
  --------------------------------------------------------------------------
  mon : process
    variable step_taken : boolean;
    variable step_idx   : integer;
  begin
    wait until rising_edge(clk);
    wait for 0 ns;

    if rst_n = '0' then
      x_push_cnt_s   <= 0;
      y_push_cnt_s   <= 0;
      mul_step_cnt_s <= 0;
      p_out_cnt_s    <= 0;
    else
      if recon_start = '1' then
        x_push_cnt_s   <= 0;
        y_push_cnt_s   <= 0;
        mul_step_cnt_s <= 0;
        p_out_cnt_s    <= 0;
      else
        if x_push_ok = '1' then x_push_cnt_s <= x_push_cnt_s + 1; end if;
        if y_push_ok = '1' then y_push_cnt_s <= y_push_cnt_s + 1; end if;

        if (x_pop_ok = '1') or (y_pop_ok = '1') then
          assert x_pop_ok = y_pop_ok
            report "STEP13 TB FAIL: pop_ok mismatch X vs Y"
            severity failure;
        end if;

        step_taken := (x_pop_ok = '1') and (y_pop_ok = '1');
        step_idx   := mul_step_cnt_s;

        if step_taken then
          mul_step_cnt_s <= mul_step_cnt_s + 1;

          if step_idx < DELTA_C then
            assert p_valid = '0'
              report "STEP13 TB FAIL: p_valid asserted during init (step_idx=" &
                     integer'image(step_idx) & " delta=" & integer'image(DELTA_C) & ")"
              severity failure;
          else
            assert p_valid = '1'
              report "STEP13 TB FAIL: missing p_valid on post-init accepted step (step_idx=" &
                     integer'image(step_idx) & ")"
              severity failure;
          end if;

          if (step_idx < DELTA_C) and (dbg_init_mode = '0') then
            report "STEP13 NOTE: dbg_init_mode is 0 during init-step; treating as debug-only."
              severity note;
          end if;
        end if;

        if p_valid = '1' then
          p_out_cnt_s <= p_out_cnt_s + 1;
        end if;

        assert p_out_cnt_s <= cfg_out_digits_s
          report "STEP13 TB FAIL: core produced > OUT digits (p_out_cnt=" &
                 integer'image(p_out_cnt_s) & " OUT=" & integer'image(cfg_out_digits_s) & ")"
          severity failure;

        assert mul_step_cnt_s <= cfg_in_digits_s
          report "STEP13 TB FAIL: core consumed > IN steps (mul_step_cnt=" &
                 integer'image(mul_step_cnt_s) & " IN=" & integer'image(cfg_in_digits_s) & ")"
          severity failure;

        assert x_push_cnt_s <= cfg_in_digits_s
          report "STEP13 TB FAIL: X pushed > IN (x_push_cnt=" &
                 integer'image(x_push_cnt_s) & " IN=" & integer'image(cfg_in_digits_s) & ")"
          severity failure;

        assert y_push_cnt_s <= cfg_in_digits_s
          report "STEP13 TB FAIL: Y pushed > IN (y_push_cnt=" &
                 integer'image(y_push_cnt_s) & " IN=" & integer'image(cfg_in_digits_s) & ")"
          severity failure;

        assert x_count <= cfg_fifo_eff_s
          report "STEP13 TB FAIL: X FIFO exceeded effective depth (x_count=" &
                 integer'image(x_count) & " eff=" & integer'image(cfg_fifo_eff_s) & ")"
          severity failure;

        assert y_count <= cfg_fifo_eff_s
          report "STEP13 TB FAIL: Y FIFO exceeded effective depth (y_count=" &
                 integer'image(y_count) & " eff=" & integer'image(cfg_fifo_eff_s) & ")"
          severity failure;

      end if;
    end if;
  end process;

  --------------------------------------------------------------------------
  -- Stimulus
  --------------------------------------------------------------------------
  stim : process
    variable seed : integer := 1234567;

    type int_vec_t is array (natural range <>) of integer;
    constant OUT_LIST : int_vec_t(0 to 3) := (16, 19, 24, 32);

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
      start_x     <= '0';
      start_y     <= '0';
      recon_start <= '0';

      allow_adv_x  <= '1';
      allow_adv_y  <= '1';
      allow_popmul <= '1';

      x_in <= W_ZERO;
      y_in <= W_ZERO;

      tick; tick;
      rst_n <= '1';
      tick;
    end procedure;

    procedure run_case(xv : w_fixed_t; yv : w_fixed_t; constant label_s : in string) is
      variable cycles : integer := 0;

      -- Fix 1: last recon value wins
      variable last_recon_i     : integer := 0;
      variable last_recon_len_i : integer := -1;
      variable final_seen       : boolean := false;

      -- Fix 3: print capture once (only for the known tricky cfg)
      variable dbg_printed      : boolean := false;

      variable x_ci   : integer;
      variable y_ci   : integer;
      variable ref_i  : integer;
      variable out_i  : integer;
      variable diff_i : integer;

      constant ONE_I : integer := 2**W_FRAC_BITS;

      variable done_all : boolean;

      variable bx  : integer := 0;
      variable by  : integer := 0;
      variable bp  : integer := 0;
      variable r10 : integer;

      -- Non-zero output digit sanity (for non-zero directed cases)
      variable p_nonzero_cnt : integer := 0;

      -- Fix 2: recon_len reset sanity
      variable len_reset_ok : boolean := false;
    begin
      reset_all;

      last_recon_i     := 0;
      last_recon_len_i := -1;
      final_seen       := false;
      dbg_printed      := false;
      p_nonzero_cnt    := 0;

      ce   <= '1';
      x_in <= xv;
      y_in <= yv;

      start_x     <= '1';
      start_y     <= '1';
      recon_start <= '1';
      tick;
      start_x     <= '0';
      start_y     <= '0';
      recon_start <= '0';

      ----------------------------------------------------------------------
      -- Fix 2: recon_len must reset to 0 within 1–2 cycles after recon_start
      ----------------------------------------------------------------------
      len_reset_ok := false;
      for i in 1 to 2 loop
        tick;
        if recon_len = 0 then
          len_reset_ok := true;
        end if;
      end loop;

      assert len_reset_ok
        report "STEP13 TB FAIL: recon_len did not reset to 0 within 2 cycles after recon_start. " &
               "label=" & label_s &
               " OUT=" & integer'image(cfg_out_digits_s) &
               " FIFOeff=" & integer'image(cfg_fifo_eff_s) &
               " recon_len=" & integer'image(recon_len)
        severity failure;

      ----------------------------------------------------------------------
      -- Main run loop
      ----------------------------------------------------------------------
      loop
        cycles := cycles + 1;
        if cycles > MAX_CYCLES_PER_CASE then
          report "STEP13 TIMEOUT SNAPSHOT " & label_s &
                 " OUT=" & integer'image(cfg_out_digits_s) &
                 " IN="  & integer'image(cfg_in_digits_s) &
                 " FIFOeff=" & integer'image(cfg_fifo_eff_s) &
                 " x_push=" & integer'image(x_push_cnt_s) &
                 " y_push=" & integer'image(y_push_cnt_s) &
                 " mul_steps=" & integer'image(mul_step_cnt_s) &
                 " p_out=" & integer'image(p_out_cnt_s) &
                 " recon_len=" & integer'image(recon_len) &
                 " x_count=" & integer'image(x_count) &
                 " y_count=" & integer'image(y_count) &
                 " x_valid=" & std_logic'image(x_valid) &
                 " y_valid=" & std_logic'image(y_valid) &
                 " adv_x=" & std_logic'image(adv_x) &
                 " adv_y=" & std_logic'image(adv_y)
            severity error;

          assert false report "STEP13 TB ERROR: timeout in " & label_s severity failure;
        end if;

        -- Stall patterns
        if bx > 0 then
          allow_adv_x <= '0'; bx := bx - 1;
        else
          seed := next_seed(seed);
          if (seed mod 80) < 8 then
            bx := 4 + (seed mod 10); allow_adv_x <= '0';
          else
            seed := next_seed(seed);
            r10 := seed mod 10;
            if r10 < 7 then allow_adv_x <= '1'; else allow_adv_x <= '0'; end if;
          end if;
        end if;

        if by > 0 then
          allow_adv_y <= '0'; by := by - 1;
        else
          seed := next_seed(seed);
          if (seed mod 80) < 8 then
            by := 4 + (seed mod 10); allow_adv_y <= '0';
          else
            seed := next_seed(seed);
            r10 := seed mod 10;
            if r10 < 7 then allow_adv_y <= '1'; else allow_adv_y <= '0'; end if;
          end if;
        end if;

        if bp > 0 then
          allow_popmul <= '0'; bp := bp - 1;
        else
          seed := next_seed(seed);
          if (seed mod 100) < 10 then
            bp := 6 + (seed mod 14); allow_popmul <= '0';
          else
            seed := next_seed(seed);
            r10 := seed mod 10;
            if r10 < 6 then allow_popmul <= '1'; else allow_popmul <= '0'; end if;
          end if;
        end if;

        tick;

        --------------------------------------------------------------------
        -- Non-zero output digit counter (sanity for directed non-zero)
        --------------------------------------------------------------------
        if p_valid = '1' then
          if p_digit /= 0 then
            p_nonzero_cnt := p_nonzero_cnt + 1;
          end if;
        end if;

        --------------------------------------------------------------------
        -- Fix 1: last recon value wins (track every out_valid)
        --------------------------------------------------------------------
        if recon_out_v = '1' then
          last_recon_i     := to_integer(recon_out);
          last_recon_len_i := recon_len;

          if recon_len = cfg_out_digits_s then
            final_seen := true;

            ----------------------------------------------------------------
            -- Fix 3: print capture moment once for the known tricky cfg
            ----------------------------------------------------------------
            if (cfg_out_digits_s = MAX_OUT_C) and
               (cfg_fifo_eff_s  = MAX_OUT_C) and
               (label_s = "DIR_0p5x0p5") and
               (not dbg_printed) then

              report "STEP13 CAPTURE DBG @ " & time'image(now) &
                     " label=" & label_s &
                     " OUT=" & integer'image(cfg_out_digits_s) &
                     " FIFOeff=" & integer'image(cfg_fifo_eff_s) &
                     " recon_len=" & integer'image(recon_len) &
                     " recon_out_i=" & integer'image(last_recon_i) &
                     " p_out_cnt=" & integer'image(p_out_cnt_s) &
                     " mul_step_cnt=" & integer'image(mul_step_cnt_s) &
                     " p_nonzero_cnt=" & integer'image(p_nonzero_cnt)
                severity note;

              dbg_printed := true;
            end if;
          end if;
        end if;

        done_all :=
          (x_push_cnt_s   = cfg_in_digits_s) and
          (y_push_cnt_s   = cfg_in_digits_s) and
          (mul_step_cnt_s = cfg_in_digits_s) and
          (p_out_cnt_s    = cfg_out_digits_s) and
          (recon_len      = cfg_out_digits_s) and
          (x_empty        = '1') and
          (y_empty        = '1') and
          (x_count        = 0) and
          (y_count        = 0);

        exit when done_all;
      end loop;

      ----------------------------------------------------------------------
      -- End-of-case checks and numeric compare
      ----------------------------------------------------------------------
      assert final_seen
        report "STEP13 TB FAIL: never observed recon_out_v at recon_len=OUT (final not seen). " &
               "label=" & label_s &
               " OUT=" & integer'image(cfg_out_digits_s) &
               " last_recon_len=" & integer'image(last_recon_len_i)
        severity failure;

      -- If expected product is non-zero (directed tests), p_nonzero_cnt must not be 0
      if (label_s = "DIR_0p5x0p5") or (label_s = "DIR_-0p5x0p5") then
        assert p_nonzero_cnt > 0
          report "TB/CORE BUG: all p_digits were zero for a non-zero directed product. label=" & label_s
          severity failure;
      end if;

      x_ci  := clamp_int(to_integer(xv));
      y_ci  := clamp_int(to_integer(yv));
      ref_i := (x_ci * y_ci) / ONE_I;

      out_i  := last_recon_i;
      diff_i := abs_i(out_i - ref_i);

      assert diff_i <= BOUND_C
        report "STEP13 TB FAIL: numeric mismatch " & label_s &
               " OUT=" & integer'image(cfg_out_digits_s) &
               " FIFOeff=" & integer'image(cfg_fifo_eff_s) &
               " out=" & integer'image(out_i) &
               " ref=" & integer'image(ref_i) &
               " diff=" & integer'image(diff_i) &
               " bound=" & integer'image(BOUND_C)
        severity failure;

      report "PASS STEP13: " & label_s &
             " OUT=" & integer'image(cfg_out_digits_s) &
             " IN="  & integer'image(cfg_in_digits_s) &
             " FIFOeff=" & integer'image(cfg_fifo_eff_s) &
             " out=" & integer'image(out_i) &
             " ref=" & integer'image(ref_i) &
             " diff=" & integer'image(diff_i)
        severity note;

      allow_adv_x  <= '1';
      allow_adv_y  <= '1';
      allow_popmul <= '1';
      tick;
    end procedure;

    variable cfg_i    : integer;
    variable mode_i   : integer;
    variable case_i   : integer;

    variable out_d    : integer;
    variable in_d     : integer;
    variable fifo_eff : integer;

    variable xv_v : w_fixed_t;
    variable yv_v : w_fixed_t;

  begin
    report "========================================" severity note;
    report "STEP13 FULL-CHAIN PARAM SWEEP START" severity note;
    report "OUT in {16,19,24,32}, IN=OUT+DELTA, FIFOeff {OUT, OUT+8}, stalls enabled" severity note;
    report "DELTA=" & integer'image(DELTA_C) severity note;
    report "MAX_OUT=" & integer'image(MAX_OUT_C) & " MAX_IN=" & integer'image(MAX_IN_C) severity note;
    report "========================================" severity note;

    for cfg_i in OUT_LIST'range loop
      out_d := OUT_LIST(cfg_i);
      in_d  := out_d + DELTA_C;

      for mode_i in 0 to 1 loop
        if mode_i = 0 then
          fifo_eff := out_d;
        else
          fifo_eff := out_d + 8;
        end if;

        cfg_out_digits_s <= out_d;
        cfg_in_digits_s  <= in_d;
        cfg_fifo_eff_s   <= fifo_eff;

        report "---- CFG: OUT=" & integer'image(out_d) &
               " IN=" & integer'image(in_d) &
               " FIFOeff=" & integer'image(fifo_eff) & " ----"
          severity note;

        run_case(to_signed(0, W_TOTAL_BITS), to_signed(0, W_TOTAL_BITS), "DIR_0x0");
        run_case(to_signed( 2**(W_FRAC_BITS-1), W_TOTAL_BITS),
                 to_signed( 2**(W_FRAC_BITS-1), W_TOTAL_BITS), "DIR_0p5x0p5");
        run_case(to_signed(-2**(W_FRAC_BITS-1), W_TOTAL_BITS),
                 to_signed( 2**(W_FRAC_BITS-1), W_TOTAL_BITS), "DIR_-0p5x0p5");

        for case_i in 1 to CASES_PER_CFG loop
          seed := next_seed(seed);
          xv_v := seed_to_wfixed(seed);
          seed := next_seed(seed);
          yv_v := seed_to_wfixed(seed);

          run_case(xv_v, yv_v, "RAND_" & integer'image(case_i));
        end loop;

      end loop;
    end loop;

    report "TB PASSED: STEP13 full-chain parameter sweep regression OK" severity note;
    wait;
  end process;

end architecture;
