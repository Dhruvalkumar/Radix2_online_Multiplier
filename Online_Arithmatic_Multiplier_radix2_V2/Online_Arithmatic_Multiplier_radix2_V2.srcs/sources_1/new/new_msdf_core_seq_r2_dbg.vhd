--- this core file is tested with the step2 till step6 so do nt modify this and further debuginnng will in the clean_v2 ---



library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

entity new_msdf_core_seq_r2_dbg_clean is
  port (
    clk        : in  std_logic;
    rst_n      : in  std_logic;  -- active-low synchronous reset
    ce         : in  std_logic;

    x_digit_in : in  sd_digit_t;
    y_digit_in : in  sd_digit_t;
    in_valid   : in  std_logic;

    p_digit_out : out sd_digit_t;
    out_valid   : out std_logic;

    -- debug taps (pure observation)
    dbg_w_reg     : out w_fixed_t;
    dbg_w_next    : out w_fixed_t;
    dbg_h1_term   : out w_fixed_t;
    dbg_v_term    : out v_fixed_t;
    dbg_v_hat     : out v_hat_t;
    dbg_p_raw     : out sd_digit_t;
    dbg_init_mode : out std_logic
  );
end entity;

architecture rtl of new_msdf_core_seq_r2_dbg_clean is

  signal W_reg  : w_fixed_t := W_ZERO;
  signal W_next : w_fixed_t := W_ZERO;

  signal E_term : w_fixed_t := W_ZERO;

  signal init_cnt_q  : integer range 0 to ONLINE_DELAY_MUL := 0;
  signal init_mode_i : std_logic;

  signal p_raw         : sd_digit_t := SD_ZERO;
  signal p_out_reg     : sd_digit_t := SD_ZERO;
  signal out_valid_reg : std_logic  := '0';

  signal V_term_s : v_fixed_t := (others => '0');
  signal v_hat_s  : v_hat_t   := (others => '0');

begin

  init_mode_i <= '1' when (init_cnt_q < ONLINE_DELAY_MUL) else '0';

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

  u_state : entity work.msdf_mul_state_update_r2
    port map (
      W_in      => W_reg,
      E_in      => E_term,
      init_mode => init_mode_i,
      W_out     => W_next,
      V_out     => V_term_s,
      v_hat     => v_hat_s,
      p_digit   => p_raw
    );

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
          W_reg <= W_next;

          if init_cnt_q < ONLINE_DELAY_MUL then
            init_cnt_q <= init_cnt_q + 1;
          end if;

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

  -- debug (no feedback)
  dbg_w_reg     <= W_reg;
  dbg_w_next    <= W_next;
  dbg_h1_term   <= E_term;
  dbg_v_term    <= V_term_s;
  dbg_v_hat     <= v_hat_s;
  dbg_p_raw     <= p_raw;
  dbg_init_mode <= init_mode_i;

end architecture;
