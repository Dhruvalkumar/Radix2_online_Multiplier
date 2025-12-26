library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;
use work.msdf_mul_pkg_r2_tb.all;

entity tb_msdf_mul_careg_h1_r2 is
end entity;

architecture tb of tb_msdf_mul_careg_h1_r2 is

  constant CLK_PERIOD    : time    := 10 ns;
  constant CA_BITS_TB    : integer := 24;
  constant CA_MAX_LEN_TB : integer := 64;

  signal clk        : std_logic := '0';
  signal rst_n      : std_logic := '0';
  signal ce         : std_logic := '1';
  signal in_valid   : std_logic := '0';
  signal x_digit_in : sd_digit_t := to_sd_digit(0);
  signal y_digit_in : sd_digit_t := to_sd_digit(0);
  signal init_mode  : std_logic;
  signal e_out      : w_fixed_t;

  subtype ca_hat_t is signed(CA_BITS_TB-1 downto 0);

  function imin(a : integer; b : integer) return integer is
  begin
    if a < b then return a; else return b; end if;
  end function;

  constant CA_LEN_SAFE : integer := CA_BITS_TB - 2;
  constant CA_LEN_EFF  : integer := imin(CA_MAX_LEN_TB, CA_LEN_SAFE);

  function next_seed(s : integer) return integer is
  begin
    return (s * 17 + 5) mod 65521;
  end function;

  function seed_to_digit(s : integer) return sd_digit_t is
    variable r : integer;
  begin
    r := s mod 3;
    if r = 0 then
      return to_sd_digit(-1);
    elsif r = 1 then
      return to_sd_digit(0);
    else
      return to_sd_digit(1);
    end if;
  end function;

  function hat_to_w_fixed_ref(hat : ca_hat_t; len : integer) return w_fixed_t is
    variable scaled : signed(CA_BITS_TB-1 downto 0);
    variable res    : w_fixed_t;
    variable sh     : integer;
  begin
    if len <= 0 then
      return (others => '0');
    end if;

    if len <= W_FRAC_BITS then
      sh := W_FRAC_BITS - len;
      scaled := shift_left(hat, sh);
    else
      sh := len - W_FRAC_BITS;
      scaled := shift_right(hat, sh);
    end if;

    res := resize(scaled, W_TOTAL_BITS);
    return res;
  end function;

  function mul_by_digit_ref(a : w_fixed_t; d : integer) return w_fixed_t is
  begin
    if d = 1 then
      return a;
    elsif d = -1 then
      return -a;
    else
      return (others => '0');
    end if;
  end function;

begin

  clk <= not clk after CLK_PERIOD/2;

  dut : entity work.msdf_mul_careg_h1_r2
    generic map (
      CA_BITS    => CA_BITS_TB,
      CA_MAX_LEN => CA_MAX_LEN_TB
    )
    port map (
      clk        => clk,
      rst_n      => rst_n,
      ce         => ce,
      in_valid   => in_valid,
      x_digit_in => x_digit_in,
      y_digit_in => y_digit_in,
      init_mode  => init_mode,
      E_out      => e_out
    );

  stim : process
    variable seed    : integer := 11;
    variable err_cnt : integer := 0;

    -- reference model regs
    variable x_hat   : ca_hat_t := (others => '0');
    variable y_hat   : ca_hat_t := (others => '0');
    variable x_len   : integer := 0;
    variable y_len   : integer := 0;
    variable init_cnt: integer := 0;

    -- expected values
    variable exp_init_mode : std_logic;
    variable exp_e         : w_fixed_t;

    -- expected H1 temps
    variable xj4_i    : integer;
    variable yj4_i    : integer;
    variable y_hat_n  : ca_hat_t;
    variable y_len_n  : integer;
    variable x_pref   : w_fixed_t;
    variable y_pref_n : w_fixed_t;
    variable t1       : w_fixed_t;
    variable t2       : w_fixed_t;
    variable sum_wide : signed(W_TOTAL_BITS+3-1 downto 0);
    variable h1_wide  : signed(W_TOTAL_BITS+3-1 downto 0);
    variable h1_fixed : w_fixed_t;

    -- pre-edge capture
    variable e_pre : w_fixed_t;

    -- loop vars (declare here for Vivado)
    variable i     : integer;
    variable ce_r  : std_logic;
    variable vld_r : std_logic;
    variable xd_r  : sd_digit_t;
    variable yd_r  : sd_digit_t;

    procedure check_sl(cond : boolean; msg : string) is
    begin
      if not cond then
        report "TB ERROR: " & msg severity error;
        err_cnt := err_cnt + 1;
      end if;
    end procedure;

    procedure check_w_eq(got : w_fixed_t; exp : w_fixed_t; msg : string) is
    begin
      if got /= exp then
        report "TB ERROR: " & msg &
               " exp=" & integer'image(to_integer(exp)) &
               " got=" & integer'image(to_integer(got))
          severity error;
        err_cnt := err_cnt + 1;
      end if;
    end procedure;

    procedure compute_expected(
      constant ce_i  : std_logic;
      constant vld_i : std_logic;
      constant xd    : sd_digit_t;
      constant yd    : sd_digit_t;
      variable exp_init : out std_logic;
      variable exp_eo   : out w_fixed_t
    ) is
    begin
      if init_cnt < ONLINE_DELAY_MUL then exp_init := '1'; else exp_init := '0'; end if;

      exp_eo := (others => '0');

      if (ce_i = '1') and (vld_i = '1') then
        xj4_i := sd_to_integer(xd);
        yj4_i := sd_to_integer(yd);

        -- y[j+1] uses updated prefix
        y_hat_n := y_hat;
        y_len_n := y_len;
        if y_len < CA_LEN_EFF then
          y_hat_n := shift_left(y_hat, 1) + to_signed(yj4_i, CA_BITS_TB);
          y_len_n := y_len + 1;
        end if;

        x_pref   := hat_to_w_fixed_ref(x_hat, x_len);
        y_pref_n := hat_to_w_fixed_ref(y_hat_n, y_len_n);

        t1 := mul_by_digit_ref(x_pref, yj4_i);
        t2 := mul_by_digit_ref(y_pref_n, xj4_i);

        sum_wide := resize(t1, sum_wide'length) + resize(t2, sum_wide'length);
        h1_wide  := shift_right(sum_wide, ONLINE_DELAY_MUL);
        h1_fixed := resize(h1_wide, W_TOTAL_BITS);

        exp_eo := h1_fixed;
      end if;
    end procedure;

    procedure update_model_after_edge(
      constant ce_i  : std_logic;
      constant vld_i : std_logic;
      constant xd    : sd_digit_t;
      constant yd    : sd_digit_t
    ) is
      variable xi : integer;
      variable yi : integer;
    begin
      if (ce_i = '1') and (vld_i = '1') then
        xi := sd_to_integer(xd);
        yi := sd_to_integer(yd);

        if x_len < CA_LEN_EFF then
          x_hat := shift_left(x_hat, 1) + to_signed(xi, CA_BITS_TB);
          x_len := x_len + 1;
        end if;

        if y_len < CA_LEN_EFF then
          y_hat := shift_left(y_hat, 1) + to_signed(yi, CA_BITS_TB);
          y_len := y_len + 1;
        end if;

        if init_cnt < ONLINE_DELAY_MUL then
          init_cnt := init_cnt + 1;
        end if;
      end if;
    end procedure;

    procedure apply_cycle_capture_pre(
      constant ce_i  : std_logic;
      constant vld_i : std_logic;
      constant xd    : sd_digit_t;
      constant yd    : sd_digit_t;
      variable e_pre_out : out w_fixed_t
    ) is
    begin
      ce         <= ce_i;
      in_valid   <= vld_i;
      x_digit_in <= xd;
      y_digit_in <= yd;

      wait for 1 ns;

      compute_expected(ce_i, vld_i, xd, yd, exp_init_mode, exp_e);

      check_sl(init_mode = exp_init_mode,
        "init_mode mismatch exp=" & std_logic'image(exp_init_mode) &
        " got=" & std_logic'image(init_mode));

      check_w_eq(e_out, exp_e, "E_out mismatch");
      e_pre_out := e_out;

      wait until rising_edge(clk);
      wait for 1 ns;

      update_model_after_edge(ce_i, vld_i, xd, yd);
    end procedure;

  begin
    -- Reset
    rst_n      <= '0';
    ce         <= '1';
    in_valid   <= '0';
    x_digit_in <= to_sd_digit(0);
    y_digit_in <= to_sd_digit(0);

    wait until rising_edge(clk);
    wait until rising_edge(clk);
    wait for 1 ns;

    rst_n <= '1';
    wait until rising_edge(clk);
    wait for 1 ns;

    x_hat    := (others => '0');
    y_hat    := (others => '0');
    x_len    := 0;
    y_len    := 0;
    init_cnt := 0;

    -- Directed checks
    apply_cycle_capture_pre('1','0', to_sd_digit(1),  to_sd_digit(1),  e_pre);
    apply_cycle_capture_pre('1','0', to_sd_digit(-1), to_sd_digit(1),  e_pre);

    -- First VALID: expect numeric match with your fixed-point scaling
    apply_cycle_capture_pre('1','1', to_sd_digit(1),  to_sd_digit(1),  e_pre);
    check_sl(to_integer(e_pre) = 256,
      "directed cycle1 numeric mismatch expected 256 got " & integer'image(to_integer(e_pre)));

    -- Second VALID
    apply_cycle_capture_pre('1','1', to_sd_digit(0),  to_sd_digit(1),  e_pre);
    check_sl(to_integer(e_pre) = 256,
      "directed cycle2 numeric mismatch expected 256 got " & integer'image(to_integer(e_pre)));

    -- Random stress
    for i in 1 to 5000 loop
      seed := next_seed(seed);
      if (seed mod 9) = 0 then ce_r := '0'; else ce_r := '1'; end if;

      seed := next_seed(seed);
      if (seed mod 5) = 0 then vld_r := '0'; else vld_r := '1'; end if;

      seed := next_seed(seed); xd_r := seed_to_digit(seed);
      seed := next_seed(seed); yd_r := seed_to_digit(seed);

      apply_cycle_capture_pre(ce_r, vld_r, xd_r, yd_r, e_pre);
    end loop;

    if err_cnt = 0 then
      report "TB PASSED: msdf_mul_careg_h1_r2 (CA-reg + H1 + init_mode + stalls/ce gating) OK."
        severity note;
    else
      assert false
        report "TB FAILED: msdf_mul_careg_h1_r2 had " & integer'image(err_cnt) & " error(s)."
        severity failure;
    end if;

    wait;
  end process;

end architecture;
