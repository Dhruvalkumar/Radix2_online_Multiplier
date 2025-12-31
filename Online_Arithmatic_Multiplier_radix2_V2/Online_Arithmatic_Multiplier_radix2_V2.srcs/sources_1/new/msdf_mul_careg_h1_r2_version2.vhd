library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

entity msdf_mul_careg_h1_r2_version2 is
  generic (
    CA_BITS    : integer := 24;
    CA_MAX_LEN : integer := 64
  );
  port (
    clk        : in  std_logic;
    rst_n      : in  std_logic; -- active-low synchronous reset
    ce         : in  std_logic;

    in_valid   : in  std_logic;
    x_digit_in : in  sd_digit_t;
    y_digit_in : in  sd_digit_t;

    init_mode  : out std_logic;
    E_out      : out w_fixed_t
  );
end entity;

architecture rtl of msdf_mul_careg_h1_r2_version2 is

  subtype ca_hat_t is signed(CA_BITS-1 downto 0);

  signal x_hat_r : ca_hat_t := (others => '0');
  signal y_hat_r : ca_hat_t := (others => '0');

  function imin(a : integer; b : integer) return integer is
  begin
    if a < b then return a; else return b; end if;
  end function;

  constant CA_LEN_SAFE : integer := CA_BITS - 2;
  constant CA_LEN_EFF  : integer := imin(CA_MAX_LEN, CA_LEN_SAFE);

  signal x_len_r    : integer range 0 to CA_LEN_EFF := 0;
  signal y_len_r    : integer range 0 to CA_LEN_EFF := 0;
  signal init_cnt_r : integer range 0 to ONLINE_DELAY_MUL := 0;

  function hat_to_w_fixed(hat : ca_hat_t; len : integer) return w_fixed_t is
    variable scaled : signed(CA_BITS-1 downto 0);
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

  function mul_by_digit(a : w_fixed_t; d : integer) return w_fixed_t is
  begin
    if d = 1 then
      return a;
    elsif d = -1 then
      return -a;
    else
      return (others => '0');
    end if;
  end function;

  function sd_to_int_safe(d : sd_digit_t; name : string) return integer is
    variable b1 : std_logic;
    variable b0 : std_logic;
  begin
    b1 := d(1);
    b0 := d(0);

    if ((b1 /= '0') and (b1 /= '1')) or ((b0 /= '0') and (b0 /= '1')) then
      report "msdf_mul_careg_h1_r2: " & name & " contains U/X. Treating as 0."
        severity warning;
      return 0;
    end if;

    if d = SD_NEG1 then
      return -1;
    elsif d = SD_ZERO then
      return 0;
    elsif d = SD_POS1 then
      return 1;
    else
      report "msdf_mul_careg_h1_r2: " & name & " illegal encoding. Treating as 0."
        severity warning;
      return 0;
    end if;
  end function;

begin

  init_mode <= '1' when init_cnt_r < ONLINE_DELAY_MUL else '0';

  -- FIX: E_out is only valid on accepted steps (ce=1 and in_valid=1)
  comb_h1 : process(rst_n, ce, in_valid, x_hat_r, y_hat_r, x_len_r, y_len_r, x_digit_in, y_digit_in)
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
  begin
    E_out <= (others => '0');

    if rst_n = '0' then
      E_out <= (others => '0');

    elsif (ce = '1') and (in_valid = '1') then
      xj4_i := sd_to_int_safe(x_digit_in, "x_digit_in");
      yj4_i := sd_to_int_safe(y_digit_in, "y_digit_in");

      -- y[j+1] uses updated prefix (append current y_{j+4})
      y_hat_n := y_hat_r;
      y_len_n := y_len_r;
      if y_len_r < CA_LEN_EFF then
        y_hat_n := shift_left(y_hat_r, 1) + to_signed(yj4_i, CA_BITS);
        y_len_n := y_len_r + 1;
      end if;

      x_pref   := hat_to_w_fixed(x_hat_r, x_len_r);
      y_pref_n := hat_to_w_fixed(y_hat_n, y_len_n);

      t1 := mul_by_digit(x_pref, yj4_i);
      t2 := mul_by_digit(y_pref_n, xj4_i);

      sum_wide := resize(t1, sum_wide'length) + resize(t2, sum_wide'length);

      h1_wide  := shift_right(sum_wide, ONLINE_DELAY_MUL);
      h1_fixed := resize(h1_wide, W_TOTAL_BITS);

      E_out <= h1_fixed;
    end if;
  end process;

  seq_regs : process(clk)
    variable xj4_i   : integer;
    variable yj4_i   : integer;
    variable step_en : boolean;
  begin
    if rising_edge(clk) then
      if rst_n = '0' then
        x_hat_r    <= (others => '0');
        y_hat_r    <= (others => '0');
        x_len_r    <= 0;
        y_len_r    <= 0;
        init_cnt_r <= 0;

      else
        step_en := (ce = '1') and (in_valid = '1');

        if step_en then
          xj4_i := sd_to_int_safe(x_digit_in, "x_digit_in");
          yj4_i := sd_to_int_safe(y_digit_in, "y_digit_in");

          if x_len_r < CA_LEN_EFF then
            x_hat_r <= shift_left(x_hat_r, 1) + to_signed(xj4_i, CA_BITS);
            x_len_r <= x_len_r + 1;
          end if;

          if y_len_r < CA_LEN_EFF then
            y_hat_r <= shift_left(y_hat_r, 1) + to_signed(yj4_i, CA_BITS);
            y_len_r <= y_len_r + 1;
          end if;

          if init_cnt_r < ONLINE_DELAY_MUL then
            init_cnt_r <= init_cnt_r + 1;
          end if;
        end if;
      end if;
    end if;
  end process;

end architecture;
