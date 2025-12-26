library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

entity msdf_mul_digit_select_r2 is
  port (
    v_hat   : in  v_hat_t;     -- signed estimate (scaled by 2^t)
    p_digit : out sd_digit_t    -- {-1,0,+1}
  );
end entity;

architecture rtl of msdf_mul_digit_select_r2 is

  -- Return true if any bit is not '0' or '1' (i.e., U/X/Z/etc.)
  function has_unknown(s : std_logic_vector) return boolean is
  begin
    for i in s'range loop
      if (s(i) /= '0') and (s(i) /= '1') then
        return true;
      end if;
    end loop;
    return false;
  end function;

begin

  -- synthesis translate_off
  assert TOP_V_BITS = 4
    report "msdf_mul_digit_select_r2: expected TOP_V_BITS=4 for radix-2, δ=3, t=2."
    severity failure;
  -- synthesis translate_on

  comb : process(v_hat)
    variable vh_slv : std_logic_vector(TOP_V_BITS-1 downto 0);
    variable vh_s   : signed(TOP_V_BITS-1 downto 0);
  begin
    -- default safe output
    p_digit <= SD_ZERO;

    vh_slv := std_logic_vector(v_hat);

    -- If v_hat is unknown at time 0 (or due to X-prop), don’t crash.
    if has_unknown(vh_slv) then
      -- synthesis translate_off
      assert false
        report "msdf_mul_digit_select_r2: v_hat contains U/X at init or due to upstream issue. Forcing p=0."
        severity warning;
      -- synthesis translate_on
      p_digit <= SD_ZERO;
    else
      vh_s := signed(v_hat);

      if (vh_s >= to_signed(SELM_POS_MIN_S, TOP_V_BITS)) and (vh_s <= to_signed(SELM_POS_MAX_S, TOP_V_BITS)) then
        p_digit <= SD_POS1;

      elsif (vh_s >= to_signed(SELM_ZERO_MIN_S, TOP_V_BITS)) and (vh_s <= to_signed(SELM_ZERO_MAX_S, TOP_V_BITS)) then
        p_digit <= SD_ZERO;

      elsif (vh_s >= to_signed(SELM_NEG_MIN_S, TOP_V_BITS)) and (vh_s <= to_signed(SELM_NEG_MAX_S, TOP_V_BITS)) then
        p_digit <= SD_NEG1;

      else
        -- This should not happen for 4-bit signed once inputs are clean,
        -- but do NOT kill the sim. Clamp and warn.
        -- synthesis translate_off
        assert false
          report "msdf_mul_digit_select_r2: v_hat numeric out of SELM windows. Forcing p=0."
          severity warning;
        -- synthesis translate_on
        p_digit <= SD_ZERO;
      end if;
    end if;
  end process;

end architecture;
