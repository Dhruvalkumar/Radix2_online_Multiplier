library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package msdf_mul_pkg_r2_core is
  --------------------------------------------------------------------
  -- Radix-2 MSDF online multiplication parameters
  -- Digit set: {-1,0,+1}, online delay δ=3, selection t=2
  --------------------------------------------------------------------
  constant MSDF_RADIX       : integer := 2;
  constant MSDF_A           : integer := 1;
  constant ONLINE_DELAY_MUL : integer := 3;

  --------------------------------------------------------------------
  -- Signed-digit encoding (2-bit two's complement)
  -- Legal: -1("11"), 0("00"), +1("01"); Illegal: -2("10")
  --------------------------------------------------------------------
  subtype sd_digit_t is signed(1 downto 0);
  type sd_digit_array is array (natural range <>) of sd_digit_t;

  constant SD_NEG1 : sd_digit_t := to_signed(-1, 2);
  constant SD_ZERO : sd_digit_t := to_signed( 0, 2);
  constant SD_POS1 : sd_digit_t := to_signed( 1, 2);

  function is_valid_sd_digit(d : sd_digit_t) return boolean;
  function sd_to_integer(d : sd_digit_t) return integer;

  --------------------------------------------------------------------
  -- Fixed-point for residual w[j] and v[j]
  -- IMPORTANT CONVENTION:
  --   W_INT_BITS INCLUDES the sign bit.
  --   Real value = integer_value / 2^W_FRAC_BITS
  --------------------------------------------------------------------
  constant W_INT_BITS   : integer := 2;   -- sign + 1 integer magnitude bit
  constant W_FRAC_BITS  : integer := 12;
  constant W_TOTAL_BITS : integer := W_INT_BITS + W_FRAC_BITS;

  subtype w_fixed_t is signed(W_TOTAL_BITS-1 downto 0);
  subtype v_fixed_t is w_fixed_t;

  constant W_ZERO  : w_fixed_t := (others => '0');
  constant V_ZERO  : v_fixed_t := (others => '0');
  constant W_SCALE : integer := 2 ** W_FRAC_BITS;

  --------------------------------------------------------------------
  -- v-hat estimate: sign + integer bits + top t fractional bits
  -- For δ=3, t=2: vhat represented by (v-1, v0, v1, v2) in lecture notes.
  --------------------------------------------------------------------
  constant V_HAT_FRAC_BITS : integer := 2;
  constant TOP_V_BITS      : integer := W_INT_BITS + V_HAT_FRAC_BITS;
  subtype  v_hat_t         is signed(TOP_V_BITS-1 downto 0);

  -- SELM thresholds in scaled units (vhat_scaled = vhat * 2^t)
  constant SELM_POS_MIN_S  : integer :=  2;
  constant SELM_POS_MAX_S  : integer :=  7;
  constant SELM_ZERO_MIN_S : integer := -2;
  constant SELM_ZERO_MAX_S : integer :=  1;
  constant SELM_NEG_MIN_S  : integer := -8;
  constant SELM_NEG_MAX_S  : integer := -3;

  function w_shift_left_1(x : w_fixed_t) return w_fixed_t;
  function v_to_vhat(v : v_fixed_t) return v_hat_t;

  -- Optional: synth-safe mapping from sd digit to fixed-point (+/-1/0)
  function sd_to_w_fixed(d : sd_digit_t) return w_fixed_t;
end package;

package body msdf_mul_pkg_r2_core is
  function is_valid_sd_digit(d : sd_digit_t) return boolean is
    variable i : integer;
  begin
    i := to_integer(d);
    return (i = -1) or (i = 0) or (i = 1);
  end function;

  function sd_to_integer(d : sd_digit_t) return integer is
  begin
    return to_integer(d);
  end function;

  function w_shift_left_1(x : w_fixed_t) return w_fixed_t is
  begin
    return shift_left(x, 1);
  end function;

  function v_to_vhat(v : v_fixed_t) return v_hat_t is
    constant MSB : integer := W_TOTAL_BITS - 1;
    constant LSB : integer := W_FRAC_BITS - V_HAT_FRAC_BITS; -- e.g. 12-2=10
  begin
    -- slice preserves signedness
    return v(MSB downto LSB);
  end function;

  function sd_to_w_fixed(d : sd_digit_t) return w_fixed_t is
  begin
    case d is
      when SD_NEG1 => return to_signed(-W_SCALE, W_TOTAL_BITS);
      when SD_ZERO => return (others => '0');
      when SD_POS1 => return to_signed( W_SCALE, W_TOTAL_BITS);
      when others  => return (others => '0'); -- illegal encoding -> safe default
    end case;
  end function;
end package body;
