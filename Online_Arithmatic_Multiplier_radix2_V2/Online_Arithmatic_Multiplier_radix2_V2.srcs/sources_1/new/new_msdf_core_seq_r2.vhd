library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

entity new_msdf_core_seq_r2 is
  port (
    clk        : in  std_logic;
    rst_n      : in  std_logic;  -- active-low synchronous reset
    ce         : in  std_logic;

    -- Convention (no-skew variant):
    -- each accepted step provides x_{j+4} and y_{j+4} (MSDF digit stream)
    x_digit_in : in  sd_digit_t;
    y_digit_in : in  sd_digit_t;
    in_valid   : in  std_logic;

    p_digit_out : out sd_digit_t;
    out_valid   : out std_logic
  );
end entity;

architecture rtl of new_msdf_core_seq_r2 is

  signal W_reg  : w_fixed_t := W_ZERO;
  signal W_next : w_fixed_t := W_ZERO;

  signal E_term : w_fixed_t := W_ZERO;

  -- We enforce δ-initialization locally (δ = ONLINE_DELAY_MUL = 3 for radix-2 here)
  signal init_cnt_q  : integer range 0 to ONLINE_DELAY_MUL := 0;
  signal init_mode_i : std_logic;

  signal p_raw         : sd_digit_t := SD_ZERO;
  signal p_out_reg     : sd_digit_t := SD_ZERO;
  signal out_valid_reg : std_logic  := '0';

begin

  -- init_mode is '1' for exactly the first δ accepted steps after reset/start
  init_mode_i <= '1' when (init_cnt_q < ONLINE_DELAY_MUL) else '0';

  --------------------------------------------------------------------
  -- CA-reg prefix builder + H1 generator
  -- E_term corresponds to:
  --   (x[j]*y_{j+4} + y[j+1]*x_{j+4}) * 2^-δ
  --
  -- NOTE: We do NOT use the init_mode coming from this block anymore.
  --       Initialization control is owned by this core (init_cnt_q/init_mode_i).
  --------------------------------------------------------------------
  u_h1 : entity work.msdf_mul_careg_h1_r2
    port map (
      clk        => clk,
      rst_n      => rst_n,
      ce         => ce,
      in_valid   => in_valid,
      x_digit_in => x_digit_in,
      y_digit_in => y_digit_in,
      init_mode  => open,
      E_out      => E_term
    );

  --------------------------------------------------------------------
  -- Online state update + digit selection (SELM)
  -- Must see a stable init_mode that is TRUE for exactly δ accepted steps.
  --------------------------------------------------------------------
  u_state : entity work.msdf_mul_state_update_r2
    port map (
      W_in      => W_reg,
      E_in      => E_term,
      init_mode => init_mode_i,
      W_out     => W_next,
      V_out     => open,
      v_hat     => open,
      p_digit   => p_raw
    );

  --------------------------------------------------------------------
  -- Handshake discipline:
  -- - A "step" happens only when (ce=1 AND in_valid=1)
  -- - During init_mode_i='1' (exactly δ steps): out_valid=0, digit discarded
  -- - After init: exactly ONE out_valid pulse per accepted step
  -- - Hold p_digit_out stable across stalls
  --------------------------------------------------------------------
  process(clk)
    variable step_en : boolean;
  begin
    if rising_edge(clk) then
      if rst_n = '0' then
        W_reg         <= W_ZERO;
        init_cnt_q    <= 0;
        p_out_reg     <= SD_ZERO;
        out_valid_reg <= '0';
      else
        out_valid_reg <= '0';

        step_en := (ce = '1') and (in_valid = '1');

        if step_en then
          -- update residual every accepted step
          W_reg <= W_next;

          -- advance init counter until it saturates at δ
          if init_cnt_q < ONLINE_DELAY_MUL then
            init_cnt_q <= init_cnt_q + 1;
          end if;

          -- output policy
          if init_mode_i = '0' then
            p_out_reg     <= p_raw;
            out_valid_reg <= '1';
          end if;
        end if;
      end if;
    end if;
  end process;

  p_digit_out <= p_out_reg;
  out_valid   <= out_valid_reg;

end architecture;


