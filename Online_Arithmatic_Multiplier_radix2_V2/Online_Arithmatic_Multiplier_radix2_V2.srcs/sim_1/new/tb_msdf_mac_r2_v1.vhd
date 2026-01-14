-- ============================================================
-- tb_msdf_mac_r2_v1.vhd
--
-- Verifies msdf_mac_r2_v1 with:
--   - directed dot-product (10 MACs) with known values
--   - random sequences (NUM_SEQS x MACS_PER_SEQ)
--
-- Key idea:
--   Each product from the multiplier has bounded error:
--     |prod_out - (x*y)/2^W_FRAC_BITS| <= PROD_BOUND_LSB_C
--
-- After N accumulations, conservative bound:
--     |acc_hw - acc_ref| <= N * PROD_BOUND_LSB_C
--
-- This TB checks the bound grows with op_count.
-- ============================================================

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

entity tb_msdf_mac_r2_v1 is
end entity;

architecture tb of tb_msdf_mac_r2_v1 is

  constant CLK_PERIOD : time := 10 ns;

  constant OUT_DIGITS_C    : integer := 24;
  constant FIFO_DEPTH_C    : integer := 32;
  constant CA_BITS_C       : integer := 28;

  constant ACC_EXTRA_BITS_C : integer := 16;

  -- per-product error bound from your multiplier TB
  constant PROD_BOUND_LSB_C : integer := 2;

  -- tests
  constant DIRECTED_MACS_C : integer := 10;

  constant NUM_SEQS_C      : integer := 50;
  constant MACS_PER_SEQ_C  : integer := 64;

  -- timeouts
  constant START_TO_VALID_LIMIT_C : integer := 800000;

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

  signal acc_out : signed(W_TOTAL_BITS+ACC_EXTRA_BITS_C-1 downto 0);
  signal acc_valid : std_logic;
  signal overflow_flag : std_logic;

begin

  clk <= not clk after CLK_PERIOD/2;

  uut : entity work.msdf_mac_r2_v1
    generic map (
      OUT_DIGITS_G     => OUT_DIGITS_C,
      FIFO_DEPTH_G     => FIFO_DEPTH_C,
      RECON_CA_BITS_G  => CA_BITS_C,
      ACC_EXTRA_BITS_G => ACC_EXTRA_BITS_C,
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

      acc_out => acc_out,
      acc_valid => acc_valid,
      overflow_flag => overflow_flag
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
      rst_n <= '0';
      ce <= '1';
      start <= '0';
      acc_clear <= '0';
      acc_load <= '0';
      x_in <= W_ZERO;
      y_in <= W_ZERO;
      tick; tick;
      rst_n <= '1';
      tick;
    end procedure;

    procedure wait_ready is
    begin
      while ready /= '1' loop
        tick;
      end loop;
    end procedure;

    procedure do_one_mac(xv : w_fixed_t; yv : w_fixed_t; variable acc_ref : inout integer; variable op_idx : inout integer; constant label_s : in string) is
      variable cycles : integer := 0;
      variable x_ci, y_ci : integer;
      variable prod_ref_i : integer;
      variable acc_hw_i   : integer;
      variable diff_i     : integer;
      variable bound_i    : integer;

      constant ONE_I : integer := 2**W_FRAC_BITS;
    begin
      wait_ready;

      x_in <= xv;
      y_in <= yv;

      -- 1-cycle start pulse
      start <= '1';
      tick;
      start <= '0';

      -- wait for acc_valid pulse
      cycles := 0;
      while acc_valid /= '1' loop
        cycles := cycles + 1;
        if cycles > START_TO_VALID_LIMIT_C then
          report "TB TIMEOUT waiting acc_valid in " & label_s severity error;
          assert false report "TB ERROR: acc_valid timeout" severity failure;
        end if;
        tick;
      end loop;

      -- update SW reference
      x_ci := clamp_int(to_integer(xv));
      y_ci := clamp_int(to_integer(yv));
      prod_ref_i := (x_ci * y_ci) / ONE_I;

      acc_ref := acc_ref + prod_ref_i;
      op_idx := op_idx + 1;

      -- compare
      acc_hw_i := to_integer(acc_out);
      diff_i := abs_i(acc_hw_i - acc_ref);

      bound_i := op_idx * PROD_BOUND_LSB_C;

      assert diff_i <= bound_i
        report "TB ERROR: ACC mismatch " & label_s &
               " op=" & integer'image(op_idx) &
               " acc_hw=" & integer'image(acc_hw_i) &
               " acc_ref=" & integer'image(acc_ref) &
               " diff=" & integer'image(diff_i) &
               " bound=" & integer'image(bound_i)
        severity failure;

      report "PASS MAC: " & label_s &
             " op=" & integer'image(op_idx) &
             " acc_hw=" & integer'image(acc_hw_i) &
             " acc_ref=" & integer'image(acc_ref) &
             " diff=" & integer'image(diff_i) &
             " bound=" & integer'image(bound_i)
        severity note;

      tick;
    end procedure;

    variable acc_ref_i : integer := 0;
    variable op_i      : integer := 0;

    -- directed values
    type vec_arr_t is array (natural range <>) of integer;
    constant X_DIR : vec_arr_t(0 to DIRECTED_MACS_C-1) := (  0,  512,  -512,  256, -256,  800, -800,  100, -100,  300);
    constant Y_DIR : vec_arr_t(0 to DIRECTED_MACS_C-1) := (  0,  512,   512, -256, -256, -700,  700, -200, -200,  123);

    variable xv_v, yv_v : w_fixed_t;

  begin
    report "========================================" severity note;
    report "TB START: msdf_mac_r2_v1" severity note;
    report "OUT_DIGITS=" & integer'image(OUT_DIGITS_C) &
           " ACC_EXTRA=" & integer'image(ACC_EXTRA_BITS_C) &
           " PROD_BOUND_LSB=" & integer'image(PROD_BOUND_LSB_C)
      severity note;
    report "========================================" severity note;

    reset_all;

    -- clear accumulator
    acc_clear <= '1';
    tick;
    acc_clear <= '0';
    tick;

    acc_ref_i := 0;
    op_i := 0;

    report "----------------------------------------" severity note;
    report "DIRECTED DOT-PRODUCT (" & integer'image(DIRECTED_MACS_C) & " MACs)" severity note;
    report "----------------------------------------" severity note;

    for k in 0 to DIRECTED_MACS_C-1 loop
      xv_v := to_signed(X_DIR(k), W_TOTAL_BITS);
      yv_v := to_signed(Y_DIR(k), W_TOTAL_BITS);
      do_one_mac(xv_v, yv_v, acc_ref_i, op_i, "DIR_" & integer'image(k));
    end loop;

    -- random sequences
    report "----------------------------------------" severity note;
    report "RANDOM SEQUENCES: " & integer'image(NUM_SEQS_C) &
           " x " & integer'image(MACS_PER_SEQ_C) severity note;
    report "----------------------------------------" severity note;

    for s in 1 to NUM_SEQS_C loop

      -- clear between sequences for clean bound growth
      acc_clear <= '1';
      tick;
      acc_clear <= '0';
      tick;

      acc_ref_i := 0;
      op_i := 0;

      for m in 1 to MACS_PER_SEQ_C loop
        seed := next_seed(seed);
        xv_v := seed_to_wfixed(seed);
        seed := next_seed(seed);
        yv_v := seed_to_wfixed(seed);

        do_one_mac(xv_v, yv_v, acc_ref_i, op_i,
                   "SEQ" & integer'image(s) & "_MAC" & integer'image(m));
      end loop;

      if (s mod 10) = 0 then
        report "Progress: completed sequences " & integer'image(s) & " / " & integer'image(NUM_SEQS_C) severity note;
      end if;

    end loop;

    report "========================================" severity note;
    report "TB PASSED: msdf_mac_r2_v1" severity note;
    wait;
  end process;

end architecture;
