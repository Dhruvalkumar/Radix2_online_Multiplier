---- this test bench is only for the internal debuggigng purpose so please avoid this file only for the learning purpose--- -- tb_v_to_vhat_exhaustive.vhd
--
-- Exhaustive + invariance unit test for v_to_vhat(v)
-- Confirms the slice boundaries:
--   MSB = W_TOTAL_BITS-1
--   LSB = W_FRAC_BITS - V_HAT_FRAC_BITS
-- and that lower bits below LSB do NOT affect v_hat.
--
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

entity tb_v_to_vhat_exhaustive is
end entity;

architecture tb of tb_v_to_vhat_exhaustive is
  constant MSB_C : integer := W_TOTAL_BITS - 1;
  constant LSB_C : integer := W_FRAC_BITS - V_HAT_FRAC_BITS;  -- e.g. 12-2 = 10
begin

  stim : process
    variable vh      : integer;
    variable v0, v1  : w_fixed_t;
    variable got0    : v_hat_t;
    variable got1    : v_hat_t;
    variable exp_hat : v_hat_t;

    -- helper to fill lower bits with a pattern
    procedure set_low_bits(variable v : inout w_fixed_t; constant ones : boolean) is
    begin
      if LSB_C > 0 then
        if ones then
          v(LSB_C-1 downto 0) := (others => '1');
        else
          v(LSB_C-1 downto 0) := (others => '0');
        end if;
      end if;
    end procedure;

  begin
    -- Sanity check for this project setup
    assert TOP_V_BITS = 4
      report "TB FAIL: expected TOP_V_BITS=4, got " & integer'image(TOP_V_BITS)
      severity failure;

    assert LSB_C >= 0
      report "TB FAIL: LSB_C negative; check W_FRAC_BITS and V_HAT_FRAC_BITS"
      severity failure;

    -- Exhaustive: for every possible 4-bit signed v_hat (-8..+7),
    -- build a v_fixed_t whose [MSB..LSB] bits equal that v_hat,
    -- then vary low bits and ensure v_to_vhat is unchanged.
    for vh in -8 to 7 loop
      exp_hat := to_signed(vh, TOP_V_BITS);

      -- Case A: low bits = 0
      v0 := (others => '0');
      v0(MSB_C downto LSB_C) := exp_hat;
      set_low_bits(v0, false);

      got0 := v_to_vhat(v0);

      assert got0 = exp_hat
        report "TB FAIL: v_to_vhat mismatch (low=0) vh=" & integer'image(vh) &
               " exp=" & integer'image(to_integer(exp_hat)) &
               " got=" & integer'image(to_integer(got0))
        severity failure;

      -- Case B: low bits = all 1s (should not affect v_hat)
      v1 := (others => '0');
      v1(MSB_C downto LSB_C) := exp_hat;
      set_low_bits(v1, true);

      got1 := v_to_vhat(v1);

      assert got1 = exp_hat
        report "TB FAIL: v_to_vhat mismatch (low=1) vh=" & integer'image(vh) &
               " exp=" & integer'image(to_integer(exp_hat)) &
               " got=" & integer'image(to_integer(got1))
        severity failure;

      assert got1 = got0
        report "TB FAIL: v_hat changed due to low bits vh=" & integer'image(vh) &
               " got0=" & integer'image(to_integer(got0)) &
               " got1=" & integer'image(to_integer(got1))
        severity failure;
    end loop;

    -- A couple semantic spot-checks (nice to keep around):
    -- v = +0.75 => v*2^t = +3 (for t=2), so v_hat should be +3
    -- v = -0.75 => v*2^t = -3, so v_hat should be -3
    -- These checks assume your representation is purely fractional and consistent with your package.
    v0 := to_signed((3 * W_SCALE) / 4, W_TOTAL_BITS);
    got0 := v_to_vhat(v0);
    assert got0 = to_signed(3, TOP_V_BITS)
      report "TB FAIL: semantic check +0.75 expected v_hat=+3 got=" &
             integer'image(to_integer(got0))
      severity failure;

    v0 := to_signed(-(3 * W_SCALE) / 4, W_TOTAL_BITS);
    got0 := v_to_vhat(v0);
    assert got0 = to_signed(-3, TOP_V_BITS)
      report "TB FAIL: semantic check -0.75 expected v_hat=-3 got=" &
             integer'image(to_integer(got0))
      severity failure;

    report "TB PASSED: v_to_vhat exhaustive slice + low-bit invariance + spot checks OK"
      severity note;

    wait;
  end process;

end architecture;
