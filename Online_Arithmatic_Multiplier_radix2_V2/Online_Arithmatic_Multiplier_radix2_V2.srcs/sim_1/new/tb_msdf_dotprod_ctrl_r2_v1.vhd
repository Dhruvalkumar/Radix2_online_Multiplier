-- ============================================================
-- tb_msdf_dotprod_ctrl_r2_v1.vhd  (Vivado-safe)
--
-- TB for dot-product controller around msdf_mac_r2_v1
-- - Loads x/w via cfg ports (no BRAM needed)
-- - Runs NUM_RUNS dot-products
-- - Checks numeric bound: |hw - ref| <= K*2 (conservative)
-- - Optional bias and ReLU are exercised too
-- ============================================================

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

entity tb_msdf_dotprod_ctrl_r2_v1 is
end entity;

architecture tb of tb_msdf_dotprod_ctrl_r2_v1 is

  constant CLK_PERIOD : time := 10 ns;

  constant K_C        : natural := 64;   -- set 784 later if you want
  constant NUM_RUNS_C : natural := 10;

  constant OUT_DIGITS_C : integer := 24;
  constant FIFO_DEPTH_C : integer := 32;
  constant CA_BITS_C    : integer := 28;
  constant ACC_EXTRA_C  : integer := 16;

  constant ACC_TOTAL_BITS_C : integer := W_TOTAL_BITS + ACC_EXTRA_C;

  -- conservative per-op product error bound (LSB units of w_fixed scaling)
  constant PROD_BOUND_PER_OP_C : integer := 2;

  -- watchdog
  constant WAIT_LIMIT_C : integer := 20000000;

  constant ONE_I : integer := 2**W_FRAC_BITS;

  signal clk   : std_logic := '0';
  signal rst_n : std_logic := '0';
  signal ce    : std_logic := '1';

  signal dp_start : std_logic := '0';
  signal dp_ready : std_logic;
  signal dp_busy  : std_logic;

  signal bias_en : std_logic := '0';
  signal bias_in : signed(ACC_TOTAL_BITS_C-1 downto 0) := (others => '0');
  signal relu_en : std_logic := '0';

  signal result_out   : signed(ACC_TOTAL_BITS_C-1 downto 0);
  signal result_valid : std_logic;
  signal ovf          : std_logic;

  signal cfg_x_we   : std_logic := '0';
  signal cfg_x_addr : unsigned(15 downto 0) := (others => '0');
  signal cfg_x_data : w_fixed_t := W_ZERO;

  signal cfg_w_we   : std_logic := '0';
  signal cfg_w_addr : unsigned(15 downto 0) := (others => '0');
  signal cfg_w_data : w_fixed_t := W_ZERO;

begin

  clk <= not clk after CLK_PERIOD/2;

  uut : entity work.msdf_dotprod_ctrl_r2_v1
    generic map (
      K_G              => K_C,
      OUT_DIGITS_G     => OUT_DIGITS_C,
      FIFO_DEPTH_G     => FIFO_DEPTH_C,
      RECON_CA_BITS_G  => CA_BITS_C,
      ACC_EXTRA_BITS_G => ACC_EXTRA_C,
      SATURATE_G       => true
    )
    port map (
      clk   => clk,
      rst_n => rst_n,
      ce    => ce,

      dp_start => dp_start,
      dp_ready => dp_ready,
      dp_busy  => dp_busy,

      bias_en  => bias_en,
      bias_in  => bias_in,
      relu_en  => relu_en,

      result_out    => result_out,
      result_valid  => result_valid,
      overflow_flag => ovf,

      cfg_x_we   => cfg_x_we,
      cfg_x_addr => cfg_x_addr,
      cfg_x_data => cfg_x_data,

      cfg_w_we   => cfg_w_we,
      cfg_w_addr => cfg_w_addr,
      cfg_w_data => cfg_w_data
    );

  stim : process
    -- PRNG seed
    variable seed : integer := 1234567;

    -- per-run working vars (declare ONCE here)
    variable run_i      : integer;
    variable i          : integer;
    variable watchdog   : integer;

    variable x_i        : w_fixed_t;
    variable w_i        : w_fixed_t;

    variable x_int      : integer;
    variable w_int      : integer;

    variable prod_ref_i : integer;
    variable ref_acc_i  : integer;

    variable hw_out_i   : integer;
    variable diff_i     : integer;
    variable bound_i    : integer;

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

    -- generate safe random w_fixed within about [-0.9, +0.9]
    function seed_to_wfixed(s : integer) return w_fixed_t is
      constant LIM : integer := (ONE_I * 9) / 10;  -- ~0.9
      variable r   : integer;
      variable v   : integer;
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
      ce   <= '1';

      dp_start <= '0';
      bias_en  <= '0';
      bias_in  <= (others => '0');
      relu_en  <= '0';

      cfg_x_we   <= '0';
      cfg_w_we   <= '0';
      cfg_x_addr <= (others => '0');
      cfg_w_addr <= (others => '0');
      cfg_x_data <= W_ZERO;
      cfg_w_data <= W_ZERO;

      tick; tick;
      rst_n <= '1';
      tick;
    end procedure;

    procedure write_x(idx : natural; v : w_fixed_t) is
    begin
      cfg_x_addr <= to_unsigned(idx, cfg_x_addr'length);
      cfg_x_data <= v;
      cfg_x_we   <= '1';
      tick;
      cfg_x_we   <= '0';
    end procedure;

    procedure write_w(idx : natural; v : w_fixed_t) is
    begin
      cfg_w_addr <= to_unsigned(idx, cfg_w_addr'length);
      cfg_w_data <= v;
      cfg_w_we   <= '1';
      tick;
      cfg_w_we   <= '0';
    end procedure;

    procedure wait_ready is
      variable w : integer := 0;
    begin
      while dp_ready /= '1' loop
        tick;
        w := w + 1;
        if w > 200000 then
          assert false report "TB ERROR: timeout waiting dp_ready" severity failure;
        end if;
      end loop;
    end procedure;

  begin
    report "========================================" severity note;
    report "TB START: msdf_dotprod_ctrl_r2_v1" severity note;
    report "K=" & integer'image(integer(K_C)) &
           " NUM_RUNS=" & integer'image(integer(NUM_RUNS_C)) severity note;
    report "========================================" severity note;

    reset_all;

    for run in 1 to integer(NUM_RUNS_C) loop
      run_i := run;

      -- reset reference accumulator
      ref_acc_i := 0;

      -- alternate bias/relu runs
      if (run_i mod 2) = 0 then
        bias_en <= '1';
        seed := next_seed(seed);
        bias_in <= resize(seed_to_wfixed(seed), ACC_TOTAL_BITS_C);
        relu_en <= '1';
      else
        bias_en <= '0';
        bias_in <= (others => '0');
        relu_en <= '0';
      end if;

      -- load vectors + build reference
      for j in 0 to integer(K_C)-1 loop
        i := j;

        seed := next_seed(seed); x_i := seed_to_wfixed(seed);
        seed := next_seed(seed); w_i := seed_to_wfixed(seed);

        write_x(natural(i), x_i);
        write_w(natural(i), w_i);

        x_int := to_integer(signed(x_i));
        w_int := to_integer(signed(w_i));

        -- fixed-point product back to Q(W_FRAC_BITS)
        prod_ref_i := (x_int * w_int) / ONE_I;
        ref_acc_i  := ref_acc_i + prod_ref_i;
      end loop;

      -- apply bias in reference if enabled
      if bias_en = '1' then
        ref_acc_i := ref_acc_i + to_integer(bias_in);
      end if;

      -- apply ReLU in reference if enabled
      if relu_en = '1' then
        if ref_acc_i < 0 then
          ref_acc_i := 0;
        end if;
      end if;

      wait_ready;

      -- start pulse
      dp_start <= '1';
      tick;
      dp_start <= '0';

      -- wait for result_valid
      watchdog := 0;
      while result_valid /= '1' loop
        tick;
        watchdog := watchdog + 1;
        if watchdog > WAIT_LIMIT_C then
          assert false report "TB ERROR: timeout waiting result_valid" severity failure;
        end if;
      end loop;

      hw_out_i := to_integer(result_out);

      diff_i  := abs_i(hw_out_i - ref_acc_i);
      bound_i := integer(K_C) * PROD_BOUND_PER_OP_C;

      assert diff_i <= bound_i
        report "TB ERROR: DOT mismatch run=" & integer'image(run_i) &
               " hw=" & integer'image(hw_out_i) &
               " ref=" & integer'image(ref_acc_i) &
               " diff=" & integer'image(diff_i) &
               " bound=" & integer'image(bound_i)
        severity failure;

      report "PASS RUN " & integer'image(run_i) &
             " hw=" & integer'image(hw_out_i) &
             " ref=" & integer'image(ref_acc_i) &
             " ovf=" & std_logic'image(ovf)
        severity note;

    end loop;

    report "TB PASSED: dot-product controller is stable and bounded." severity note;
    wait;
  end process;

end architecture;
