library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

-- Residual V-step for radix-2 MSDF online multiplication:
--   v[j] = 2*w[j] + E[j]
-- where all values are in the same fixed-point scaling (2^W_FRAC_BITS).
--
-- NOTE: This block assumes E_in is already correctly scaled/aligned by the upstream logic.

entity msdf_mul_residual_r2 is
  port (
    W_in  : in  w_fixed_t;  -- w[j]
    E_in  : in  w_fixed_t;  -- E[j] (H1 term), same scaling
    V_out : out v_fixed_t;  -- v[j]
    v_hat : out v_hat_t     -- vhat[j] = sign + integer bits + top t fractional bits
  );
end entity msdf_mul_residual_r2;

architecture rtl of msdf_mul_residual_r2 is
begin
  -- One combinational calculation, no delta-cycle surprises.
  comb : process(W_in, E_in)
    variable vcalc : v_fixed_t;
  begin
    vcalc := w_shift_left_1(W_in) + E_in;  -- v = 2*w + E
    V_out <= vcalc;
    v_hat <= v_to_vhat(vcalc);
  end process;
end architecture rtl;
