library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

entity tb_msdf_mul_word_int8_q1_7 is
end entity;

architecture tb of tb_msdf_mul_word_int8_q1_7 is
  constant CLK_PERIOD : time := 10 ns;

  signal clk   : std_logic := '0';
  signal rst_n : std_logic := '0';
  signal ce    : std_logic := '1';

  signal start : std_logic := '0';
  signal x8    : signed(7 downto 0) := (others => '0');
  signal w8    : signed(7 downto 0) := (others => '0');

  signal done : std_logic;
  signal busy : std_logic;
  signal prod : w_fixed_t;

  function abs_i(x : integer) return integer is
  begin
    if x < 0 then return -x; else return x; end if;
  end function;

  -- expected output in 2^12 scaling:
  -- x_real = x_q17 / 128, w_real = w_q17 / 128
  -- prod_scaled_2p12 = (x_real*w_real) * 4096
  --                  = (x_q17*w_q17)/16384 * 4096
  --                  = (x_q17*w_q17)/4
  function expected_scaled(x_q17 : integer; w_q17 : integer) return integer is
  begin
    return (x_q17 * w_q17) / 4; -- truncates toward zero
  end function;

  procedure run_case(
    signal clk_s   : in  std_logic;
    signal start_s : out std_logic;
    signal x8_s    : out signed(7 downto 0);
    signal w8_s    : out signed(7 downto 0);
    signal done_s  : in  std_logic;
    signal prod_s  : in  w_fixed_t;
    constant label_s : in string;
    constant x_q17   : in integer;
    constant w_q17   : in integer;
    constant tol_lsb : in integer
  ) is
    constant MAX_WAIT_CYCLES : integer := 5000;

    variable exp_i : integer;
    variable got_i : integer;
    variable err_i : integer;

    variable cycles : integer := 0;
  begin
    -- apply inputs
    x8_s <= to_signed(x_q17, 8);
    w8_s <= to_signed(w_q17, 8);

    -- 1-cycle start pulse
    wait until rising_edge(clk_s);
    start_s <= '1';
    wait until rising_edge(clk_s);
    start_s <= '0';

    -- wait for done (robust: check after delta each cycle)
    cycles := 0;
    loop
      wait until rising_edge(clk_s);
      wait for 0 ns; -- allow UUT signal updates to settle
      exit when done_s = '1';

      cycles := cycles + 1;
      if cycles = MAX_WAIT_CYCLES then
        assert false
          report "TIMEOUT waiting for done in case: " & label_s
          severity failure;
      end if;
    end loop;

    got_i := to_integer(signed(prod_s));
    exp_i := expected_scaled(x_q17, w_q17);
    err_i := got_i - exp_i;

    report "CASE " & label_s
      & " | x_q1.7=" & integer'image(x_q17)
      & " w_q1.7=" & integer'image(w_q17)
      & " | expected=" & integer'image(exp_i)
      & " got=" & integer'image(got_i)
      & " err=" & integer'image(err_i)
      severity note;

    assert (abs_i(err_i) <= tol_lsb)
      report "FAIL: " & label_s
        & " expected=" & integer'image(exp_i)
        & " got=" & integer'image(got_i)
        & " err=" & integer'image(err_i)
        & " (tolerance=" & integer'image(tol_lsb) & " LSB)"
      severity error;

    wait for 5*CLK_PERIOD;
  end procedure;

begin
  clk <= not clk after CLK_PERIOD/2;

  uut : entity work.msdf_mul_word_int8_q1_7
    generic map (
      N_DIGITS     => 20,
      OUT_DIGITS   => 12,
      GUARD_DIGITS => 2
    )
    port map (
      clk   => clk,
      rst_n => rst_n,
      ce    => ce,
      start => start,
      x8    => x8,
      w8    => w8,
      done  => done,
      busy  => busy,
      prod  => prod
    );

  stim : process
  begin
    -- reset hygiene
    rst_n <= '0';
    start <= '0';
    x8    <= (others => '0');
    w8    <= (others => '0');

    -- keep reset low for some clocks
    wait for 10*CLK_PERIOD;
    wait until rising_edge(clk);
    rst_n <= '1';

    wait for 5*CLK_PERIOD;

    report "---- Directed Q1.7 cases (prod scaled by 2^12) ----" severity note;

    -- tolerance: allow small truncation error
    run_case(clk, start, x8, w8, done, prod, "0.5 * 0.5",        64,   64,  2);  -- exp 1024
    run_case(clk, start, x8, w8, done, prod, "-0.5 * 0.25",     -64,   32,  2);  -- exp -512
    run_case(clk, start, x8, w8, done, prod, "-1.0 * 0.75",    -128,   96,  2);  -- exp -3072
    run_case(clk, start, x8, w8, done, prod, "0.75 * 0.75",      96,   96,  2);  -- exp 2304

    report "All tests completed for msdf_mul_word_int8_q1_7." severity note;
    wait;
  end process;

end architecture;
