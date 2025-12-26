library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;
use work.msdf_mul_pkg_r2_tb.all;

entity tb_msdf_mul_digit_select_r2 is
end entity;

architecture tb of tb_msdf_mul_digit_select_r2 is
  signal v_hat_s : v_hat_t := (others => '0');
  signal p_s     : sd_digit_t;

  -- vi in [-8..+7] for TOP_V_BITS=4
  function vi_to_vhat(vi : integer) return v_hat_t is
  begin
    return to_signed(vi, TOP_V_BITS);
  end function;

  function expected_digit_from_vi(vi : integer) return sd_digit_t is
  begin
    if (vi >= SELM_POS_MIN_S) and (vi <= SELM_POS_MAX_S) then
      return SD_POS1;
    elsif (vi >= SELM_ZERO_MIN_S) and (vi <= SELM_ZERO_MAX_S) then
      return SD_ZERO;
    elsif (vi >= SELM_NEG_MIN_S) and (vi <= SELM_NEG_MAX_S) then
      return SD_NEG1;
    else
      return SD_ZERO;
    end if;
  end function;

begin
  dut : entity work.msdf_mul_digit_select_r2
    port map (
      v_hat   => v_hat_s,
      p_digit => p_s
    );

  stim : process
    variable vi   : integer;
    variable expd : sd_digit_t;
    variable goti : integer;
  begin
    -- Sanity checks (matches δ=3, t=2 selection intervals)
    assert TOP_V_BITS = 4 severity failure;
    assert (SELM_POS_MIN_S = 2) and (SELM_POS_MAX_S = 7) severity failure;
    assert (SELM_ZERO_MIN_S = -2) and (SELM_ZERO_MAX_S = 1) severity failure;
    assert (SELM_NEG_MIN_S = -8) and (SELM_NEG_MAX_S = -3) severity failure;

    -- Explicit boundary checks (fast debug)
    v_hat_s <= vi_to_vhat(-8); wait for 1 ns; assert p_s = SD_NEG1 severity error;
    v_hat_s <= vi_to_vhat(-3); wait for 1 ns; assert p_s = SD_NEG1 severity error;
    v_hat_s <= vi_to_vhat(-2); wait for 1 ns; assert p_s = SD_ZERO severity error;
    v_hat_s <= vi_to_vhat( 1); wait for 1 ns; assert p_s = SD_ZERO severity error;
    v_hat_s <= vi_to_vhat( 2); wait for 1 ns; assert p_s = SD_POS1 severity error;
    v_hat_s <= vi_to_vhat( 7); wait for 1 ns; assert p_s = SD_POS1 severity error;

    -- Exhaustive sweep
    for vi in -8 to 7 loop
      v_hat_s <= vi_to_vhat(vi);
      wait for 1 ns;

      expd := expected_digit_from_vi(vi);

      assert p_s = expd
        report "TB ERROR: SELM mismatch for vi=" & integer'image(vi)
        severity error;

      goti := sd_to_integer(p_s);
      assert (goti = -1) or (goti = 0) or (goti = 1)
        report "TB ERROR: illegal digit output for vi=" & integer'image(vi)
        severity error;
    end loop;

    report "TB PASSED: msdf_mul_digit_select_r2 exhaustive SELM mapping OK."
      severity note;

    wait;
  end process;

end architecture;
