library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

entity msdf_mul_state_update_r2 is
  port (
    W_in      : in  w_fixed_t;
    E_in      : in  w_fixed_t;

    init_mode : in  std_logic;

    W_out     : out w_fixed_t;

    V_out     : out v_fixed_t;
    v_hat     : out v_hat_t;
    p_digit   : out sd_digit_t
  );
end entity;

architecture rtl of msdf_mul_state_update_r2 is
  signal v_int     : v_fixed_t;
  signal v_hat_int : v_hat_t;
  signal p_raw     : sd_digit_t;
begin

  -- V-step + vhat extraction: v = 2*w + E
  u_residual : entity work.msdf_mul_residual_r2
    port map (
      W_in  => W_in,
      E_in  => E_in,
      V_out => v_int,
      v_hat => v_hat_int
    );

  -- SELM digit selection from vhat
  u_digit_select : entity work.msdf_mul_digit_select_r2
    port map (
      v_hat   => v_hat_int,
      p_digit => p_raw
    );

  -- Single clean comb process (no delta-cycle spaghetti, no process(all))
  comb : process(v_int, v_hat_int, p_raw, init_mode)
    variable p_use  : sd_digit_t;
    variable p_fx   : w_fixed_t;
    variable w_next : w_fixed_t;
  begin
    -- Always export observability
    V_out <= v_int;
    v_hat <= v_hat_int;

    if init_mode = '1' then
      -- Initialization phase: force p=0 and w_next = v
      p_use  := SD_ZERO;
      w_next := w_fixed_t(v_int);
    else
      -- Hardware-robust: if anything illegal happens, clamp instead of exploding
      if is_valid_sd_digit(p_raw) then
        p_use := p_raw;
      else
        p_use := SD_ZERO;
      end if;

      p_fx   := sd_to_w_fixed(p_use);
      w_next := w_fixed_t(v_int - p_fx);
    end if;

    p_digit <= p_use;
    W_out   <= w_next;

    -- synthesis translate_off
    assert is_valid_sd_digit(p_use)
      report "msdf_mul_state_update_r2: illegal p_digit (should be -1/0/+1)"
      severity failure;
    -- synthesis translate_on
  end process;

end architecture;




