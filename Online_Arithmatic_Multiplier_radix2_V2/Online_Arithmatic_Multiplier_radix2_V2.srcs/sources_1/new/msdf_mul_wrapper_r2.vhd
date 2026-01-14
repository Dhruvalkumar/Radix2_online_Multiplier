-- ============================================================
-- msdf_mul_wrapper_r2 (Vivado / VHDL-2008 safe) - ROOT FIX
--
-- Root fix:
--   DONE is based on delivered digit stream, not recon_len.
--   We count successful pushes into the output digit FIFO.
--   recon_in_valid is aligned to the same successful push event.
--
-- Keeps your existing functionality:
--   - soft reset sequencing
--   - generators, FIFOs, core
--   - p_ready backpressure through output FIFO
--   - busy stays high until output FIFO drains
-- ============================================================

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

entity msdf_mul_wrapper_r2 is
  generic (
    OUT_DIGITS_G    : integer := 24;
    FIFO_DEPTH_G    : integer := 32;
    RECON_CA_BITS_G : integer := 28
  );
  port (
    clk   : in  std_logic;
    rst_n : in  std_logic;
    ce    : in  std_logic;

    start : in  std_logic;
    x_in  : in  w_fixed_t;
    y_in  : in  w_fixed_t;

    ready : out std_logic;
    busy  : out std_logic;

    p_digit : out sd_digit_t;
    p_valid : out std_logic;
    p_ready : in  std_logic;

    prod_out   : out w_fixed_t;
    prod_valid : out std_logic;

    dbg_w_reg     : out w_fixed_t;
    dbg_w_next    : out w_fixed_t;
    dbg_h1_term   : out w_fixed_t;
    dbg_v_term    : out v_fixed_t;
    dbg_v_hat     : out v_hat_t;
    dbg_p_raw     : out sd_digit_t;
    dbg_init_mode : out std_logic;

    err_start_while_busy : out std_logic
  );
end entity;

architecture rtl of msdf_mul_wrapper_r2 is

  constant OUT_DIGITS_C : integer := OUT_DIGITS_G;
  constant IN_DIGITS_C  : integer := OUT_DIGITS_G + ONLINE_DELAY_MUL;

  type state_t is (IDLE, CLR0, CLR1, START_RUN, RUN, DONE);
  signal state : state_t := IDLE;

  signal soft_rst_active : std_logic := '0';
  signal rst_n_i         : std_logic := '0';
  signal run_active      : std_logic := '0';

  signal x_in_r : w_fixed_t := W_ZERO;
  signal y_in_r : w_fixed_t := W_ZERO;

  signal prod_valid_r : std_logic := '0';
  signal err_r        : std_logic := '0';

  signal start_x     : std_logic := '0';
  signal start_y     : std_logic := '0';
  signal recon_start : std_logic := '0';

  -- X gen
  signal adv_x   : std_logic := '0';
  signal x_digit : sd_digit_t;
  signal x_valid : std_logic;
  signal x_busy  : std_logic;

  -- Y gen
  signal adv_y   : std_logic := '0';
  signal y_digit : sd_digit_t;
  signal y_valid : std_logic;
  signal y_busy  : std_logic;

  -- X FIFO
  signal x_push    : std_logic := '0';
  signal x_pop     : std_logic := '0';
  signal x_dout    : sd_digit_t;
  signal x_empty   : std_logic;
  signal x_full    : std_logic;
  signal x_count   : integer range 0 to FIFO_DEPTH_G;
  signal x_push_ok : std_logic;
  signal x_pop_ok  : std_logic;

  -- Y FIFO
  signal y_push    : std_logic := '0';
  signal y_pop     : std_logic := '0';
  signal y_dout    : sd_digit_t;
  signal y_empty   : std_logic;
  signal y_full    : std_logic;
  signal y_count   : integer range 0 to FIFO_DEPTH_G;
  signal y_push_ok : std_logic;
  signal y_pop_ok  : std_logic;

  -- Mult core
  signal mul_in_valid : std_logic := '0';
  signal p_core_digit : sd_digit_t;
  signal p_core_valid : std_logic;

  -- P FIFO
  signal p_push      : std_logic := '0';
  signal p_pop       : std_logic := '0';
  signal p_dout      : sd_digit_t;
  signal p_empty     : std_logic;
  signal p_full      : std_logic;
  signal p_count     : integer range 0 to FIFO_DEPTH_G;
  signal p_push_ok   : std_logic;
  signal p_pop_ok    : std_logic;

  -- Recon
  signal recon_out      : w_fixed_t;
  signal recon_out_v    : std_logic;
  signal recon_len      : integer range 0 to OUT_DIGITS_C;
  signal recon_in_valid : std_logic := '0';

  -- advance requests
  signal req_x      : std_logic := '0';
  signal req_y      : std_logic := '0';
  signal fire_adv_x : std_logic := '0';
  signal fire_adv_y : std_logic := '0';

  -- counters
  signal x_push_cnt   : integer range 0 to IN_DIGITS_C := 0;
  signal y_push_cnt   : integer range 0 to IN_DIGITS_C := 0;
  signal mul_step_cnt : integer range 0 to IN_DIGITS_C := 0;

  -- ROOT FIX counter: how many digits were successfully pushed into P FIFO
  signal p_sent_cnt   : integer range 0 to OUT_DIGITS_C := 0;

  signal pop_mul      : std_logic := '0';

  -- push accepted event for P FIFO
  signal p_push_fire  : std_logic := '0';

begin

  rst_n_i <= rst_n and (not soft_rst_active);

  run_active <= '1' when (state = RUN) else '0';

  ready <= '1' when (state = IDLE) else '0';

  busy <= '1' when (state = CLR0) or (state = CLR1) or
                   (state = START_RUN) or (state = RUN) or (state = DONE)
          else '0';

  prod_out   <= recon_out;
  prod_valid <= prod_valid_r;

  err_start_while_busy <= err_r;

  start_x     <= '1' when (state = START_RUN) else '0';
  start_y     <= '1' when (state = START_RUN) else '0';
  recon_start <= '1' when (state = START_RUN) else '0';

  u_gen_x : entity work.sfix_to_msdf2_stream_r2
    generic map ( N_DIGITS => IN_DIGITS_C )
    port map (
      clk       => clk,
      rst_n     => rst_n_i,
      ce        => ce,
      start     => start_x,
      advance   => adv_x,
      x_in      => x_in_r,
      digit_out => x_digit,
      valid     => x_valid,
      done      => open,
      busy      => x_busy
    );

  u_gen_y : entity work.sfix_to_msdf2_stream_r2
    generic map ( N_DIGITS => IN_DIGITS_C )
    port map (
      clk       => clk,
      rst_n     => rst_n_i,
      ce        => ce,
      start     => start_y,
      advance   => adv_y,
      x_in      => y_in_r,
      digit_out => y_digit,
      valid     => y_valid,
      done      => open,
      busy      => y_busy
    );

  x_push <= x_valid when (state = RUN) else '0';
  y_push <= y_valid when (state = RUN) else '0';

  u_fifo_x : entity work.sd_digit_fifo_r2
    generic map ( DEPTH => FIFO_DEPTH_G )
    port map (
      clk     => clk, rst_n => rst_n_i, ce => ce,
      push    => x_push, din => x_digit,
      pop     => x_pop,  dout => x_dout,
      empty   => x_empty, full => x_full, count => x_count,
      push_ok => x_push_ok, pop_ok => x_pop_ok
    );

  u_fifo_y : entity work.sd_digit_fifo_r2
    generic map ( DEPTH => FIFO_DEPTH_G )
    port map (
      clk     => clk, rst_n => rst_n_i, ce => ce,
      push    => y_push, din => y_digit,
      pop     => y_pop,  dout => y_dout,
      empty   => y_empty, full => y_full, count => y_count,
      push_ok => y_push_ok, pop_ok => y_pop_ok
    );

  fire_adv_x <= '1' when (run_active = '1') and (ce = '1') and
                        (req_x = '1') and (x_busy = '1') and
                        (x_full = '0') and (x_push_cnt < IN_DIGITS_C)
               else '0';

  fire_adv_y <= '1' when (run_active = '1') and (ce = '1') and
                        (req_y = '1') and (y_busy = '1') and
                        (y_full = '0') and (y_push_cnt < IN_DIGITS_C)
               else '0';

  adv_x <= fire_adv_x;
  adv_y <= fire_adv_y;

  -- Also stop advancing once we already delivered OUT_DIGITS_C digits
  pop_mul <= '1' when (run_active = '1') and (ce = '1') and
                     (p_sent_cnt < OUT_DIGITS_C) and
                     (mul_step_cnt < IN_DIGITS_C) and
                     (x_empty = '0') and (y_empty = '0') and
                     (p_full = '0')
             else '0';

  x_pop <= pop_mul;
  y_pop <= pop_mul;
  mul_in_valid <= pop_mul;

  u_mul : entity work.new_msdf_core_seq_r2_dbg_clean
    port map (
      clk        => clk,
      rst_n      => rst_n_i,
      ce         => ce,
      x_digit_in => x_dout,
      y_digit_in => y_dout,
      in_valid   => mul_in_valid,
      p_digit_out=> p_core_digit,
      out_valid  => p_core_valid,

      dbg_w_reg     => dbg_w_reg,
      dbg_w_next    => dbg_w_next,
      dbg_h1_term   => dbg_h1_term,
      dbg_v_term    => dbg_v_term,
      dbg_v_hat     => dbg_v_hat,
      dbg_p_raw     => dbg_p_raw,
      dbg_init_mode => dbg_init_mode
    );

  -- Only push digits while we still need them
  p_push <= p_core_valid when (run_active = '1') and (p_sent_cnt < OUT_DIGITS_C) else '0';

  p_pop  <= '1' when (ce = '1') and (p_ready = '1') and (p_empty = '0') else '0';

  u_fifo_p : entity work.sd_digit_fifo_r2
    generic map ( DEPTH => FIFO_DEPTH_G )
    port map (
      clk     => clk, rst_n => rst_n_i, ce => ce,
      push    => p_push, din => p_core_digit,
      pop     => p_pop,  dout => p_dout,
      empty   => p_empty, full => p_full, count => p_count,
      push_ok => p_push_ok, pop_ok => p_pop_ok
    );

  p_digit <= p_dout;
  p_valid <= '0' when (p_empty = '1') else '1';

  -- Push-accepted event (align recon and delivered digits)
  p_push_fire <= '1' when (ce = '1') and (p_push = '1') and (p_full = '0') else '0';

  recon_in_valid <= p_push_fire;

  u_recon : entity work.msdf_mul_otfc_recon_r2
    generic map (
      CA_BITS    => RECON_CA_BITS_G,
      MAX_DIGITS => OUT_DIGITS_C
    )
    port map (
      clk         => clk,
      rst_n       => rst_n_i,
      ce          => ce,
      start       => recon_start,
      in_valid    => recon_in_valid,
      d_in        => p_core_digit,
      recon_out   => recon_out,
      out_valid   => recon_out_v,
      digit_count => recon_len
    );

  process(clk)
    variable nx : std_logic;
    variable ny : std_logic;
    variable last_push : std_logic;
  begin
    if rising_edge(clk) then
      if rst_n = '0' then
        state           <= IDLE;
        soft_rst_active <= '0';
        x_in_r <= W_ZERO;
        y_in_r <= W_ZERO;
        req_x <= '0'; req_y <= '0';
        x_push_cnt <= 0; y_push_cnt <= 0; mul_step_cnt <= 0;
        p_sent_cnt <= 0;
        prod_valid_r <= '0';
        err_r <= '0';

      else
        prod_valid_r <= '0';

        if ce = '1' then

          if state = IDLE then
            err_r <= '0';
          end if;

          last_push := '0';
          if (p_push_fire = '1') and (p_sent_cnt = OUT_DIGITS_C-1) then
            last_push := '1';
          end if;

          if state = RUN then
            if (x_push_ok = '1') and (x_push_cnt < IN_DIGITS_C) then x_push_cnt <= x_push_cnt + 1; end if;
            if (y_push_ok = '1') and (y_push_cnt < IN_DIGITS_C) then y_push_cnt <= y_push_cnt + 1; end if;
            if (x_pop_ok = '1') and (y_pop_ok = '1') and (mul_step_cnt < IN_DIGITS_C) then mul_step_cnt <= mul_step_cnt + 1; end if;

            if (p_push_fire = '1') and (p_sent_cnt < OUT_DIGITS_C) then
              p_sent_cnt <= p_sent_cnt + 1;
            end if;

            -- ROOT FIX DONE: based on delivered digit stream count
            if last_push = '1' then
              prod_valid_r <= '1';
              state <= DONE;
            end if;

            nx := req_x; ny := req_y;

            if (x_push_ok = '1') and (x_busy = '1') and (x_push_cnt < IN_DIGITS_C) then nx := '1'; end if;
            if (y_push_ok = '1') and (y_busy = '1') and (y_push_cnt < IN_DIGITS_C) then ny := '1'; end if;

            if fire_adv_x = '1' then nx := '0'; end if;
            if fire_adv_y = '1' then ny := '0'; end if;

            req_x <= nx;
            req_y <= ny;
          end if;

          case state is
            when IDLE =>
              soft_rst_active <= '0';
              req_x <= '0'; req_y <= '0';
              x_push_cnt <= 0; y_push_cnt <= 0; mul_step_cnt <= 0;
              p_sent_cnt <= 0;

              if start = '1' then
                x_in_r <= x_in;
                y_in_r <= y_in;
                soft_rst_active <= '1';
                state <= CLR0;
              end if;

            when CLR0 =>
              soft_rst_active <= '1';
              state <= CLR1;

            when CLR1 =>
              soft_rst_active <= '0';
              state <= START_RUN;

            when START_RUN =>
              req_x <= '1';
              req_y <= '1';
              x_push_cnt <= 0; y_push_cnt <= 0; mul_step_cnt <= 0;
              p_sent_cnt <= 0;
              state <= RUN;

            when RUN =>
              null;

            when DONE =>
              -- stay busy until output digit FIFO drained
              if p_empty = '1' then
                state <= IDLE;
              end if;

            when others =>
              state <= IDLE;
          end case;

          if (start = '1') and (state /= IDLE) then
            err_r <= '1';
          end if;

        end if;
      end if;
    end if;
  end process;

end architecture;
