library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

package msdf_mul_pkg_r2_tb is
  type sign3_t is (NEGATIVE, ZERO, POSITIVE);

  function to_sd_digit(i : integer) return sd_digit_t;
  function sd_to_integer_checked(d : sd_digit_t) return integer;
  function digit_sign(d : sd_digit_t) return sign3_t;

  subtype pos_int_t is integer range 1 to integer'high;

  function int_to_w_fixed(i : integer) return w_fixed_t;
  function frac_to_w_fixed(num : integer; den : pos_int_t) return w_fixed_t;

  function vhat_to_scaled_int(vh : v_hat_t) return integer;
end package;

package body msdf_mul_pkg_r2_tb is
  function to_sd_digit(i : integer) return sd_digit_t is
  begin
    case i is
      when -1 => return SD_NEG1;
      when  0 => return SD_ZERO;
      when  1 => return SD_POS1;
      when others =>
        assert false
          report "to_sd_digit: out of range [-1,1], got " & integer'image(i)
          severity failure;
        return SD_ZERO;
    end case;
  end function;

  function sd_to_integer_checked(d : sd_digit_t) return integer is
    variable i : integer;
  begin
    i := to_integer(d);
    assert (i = -1) or (i = 0) or (i = 1)
      report "sd_to_integer_checked: illegal sd digit encoding, value=" & integer'image(i)
      severity failure;
    return i;
  end function;

  function digit_sign(d : sd_digit_t) return sign3_t is
    variable i : integer;
  begin
    i := sd_to_integer_checked(d);
    if i < 0 then return NEGATIVE;
    elsif i > 0 then return POSITIVE;
    else return ZERO;
    end if;
  end function;

  function int_to_w_fixed(i : integer) return w_fixed_t is
    variable scaled : integer;
  begin
    scaled := i * W_SCALE;
    return to_signed(scaled, W_TOTAL_BITS);
  end function;

  function frac_to_w_fixed(num : integer; den : pos_int_t) return w_fixed_t is
    variable scaled : integer;
  begin
    scaled := (num * W_SCALE) / den; -- TB-only
    return to_signed(scaled, W_TOTAL_BITS);
  end function;

  function vhat_to_scaled_int(vh : v_hat_t) return integer is
  begin
    -- v_hat_t already represents vhat * 2^t when interpreted as signed integer
    return to_integer(vh);
  end function;
end package body;
