library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;
use work.msdf_mul_pkg_r2_tb.all;

entity tb_msdf_mul_state_update_r2 is
end entity;

architecture tb of tb_msdf_mul_state_update_r2 is
  signal w_in      : w_fixed_t := (others => '0');
  signal e_in      : w_fixed_t := (others => '0');
  signal init_mode : std_logic := '0';

  signal w_out     : w_fixed_t;
  signal v_out     : v_fixed_t;
  signal v_hat_s   : v_hat_t;
  signal p_digit_s : sd_digit_t;

  function next_seed(s : integer) return integer is
  begin
    return (s * 17 + 5) mod 65521;
  end function;

  -- Bound random magnitudes so BOTH:
  --   v = 2w + e
  --   w_next = v - p (|p| = 1.0 = W_SCALE)
  -- cannot overflow in W_TOTAL_BITS.
  function safe_bound return integer is
    variable M : integer;
    variable P : integer;
    variable B : integer;
  begin
    assert W_TOTAL_BITS <= 30
      report "TB: W_TOTAL_BITS too large for integer pow() safety."
      severity failure;

    M := (2 ** (W_TOTAL_BITS-1)) - 1;
    P := W_SCALE; -- 1.0 in fixed-point integer units
    B := (M - P) / 3;

    if B < 2 then
      B := 2;
    end if;

    return B;
  end function;

  function seed_to_w_fixed(s : integer) return w_fixed_t is
    variable B    : integer;
    variable span : integer;
    variable r    : integer;
    variable val  : integer;
  begin
    B := safe_bound;
    span := 2*B + 1;
    r := s mod span;
    val := r - B;
    return to_signed(val, W_TOTAL_BITS);
  end function;

  function expected_p_from_vhat(vh : v_hat_t) return sd_digit_t is
    variable vi : integer;
  begin
    -- vh already represents (vhat * 2^t)
    vi := to_integer(vh);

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

  -- Build a V such that v_to_vhat(V) == to_signed(vi, TOP_V_BITS),
  -- while low_offset only touches bits below the vhat LSB.
  function make_v_for_vi(vi : integer; low_offset : integer) return v_fixed_t is
    constant LSB : integer := W_FRAC_BITS - V_HAT_FRAC_BITS;
    variable v   : signed(W_TOTAL_BITS-1 downto 0) := (others => '0');
    variable lo  : integer;
  begin
    -- clamp low_offset to [0 .. 2^LSB - 1]
    if LSB = 0 then
      lo := 0;
    else
      lo := low_offset mod (2 ** LSB);
    end if;

    -- Top slice is exactly vhat (TOP_V_BITS wide)
    v(W_TOTAL_BITS-1 downto LSB) := to_signed(vi, TOP_V_BITS);

    if LSB > 0 then
      v(LSB-1 downto 0) := to_signed(lo, LSB);
    end if;

    return v;
  end function;

begin
  dut : entity work.msdf_mul_state_update_r2
    port map (
      W_in      => w_in,
      E_in      => e_in,
      init_mode => init_mode,
      W_out     => w_out,
      V_out     => v_out,
      v_hat     => v_hat_s,
      p_digit   => p_digit_s
    );

  stim : process
    variable seed  : integer := 11;
    variable wv    : w_fixed_t;
    variable ev    : w_fixed_t;

    variable vexp  : v_fixed_t;
    variable vhxp  : v_hat_t;
    variable pexp  : sd_digit_t;
    variable wexp  : w_fixed_t;

    variable vi    : integer;
    variable k     : integer;

    constant LSB_C : integer := W_FRAC_BITS - V_HAT_FRAC_BITS;

    type int_arr is array (natural range <>) of integer;
    constant OFFS : int_arr :=
      (0, 1, 2, (2**(LSB_C-1)), (2**LSB_C)-1);
  begin
    -- Sanity: this TB is for radix-2, δ=3, t=2 setup
    assert (V_HAT_FRAC_BITS = 2) report "TB: expected t=2 (V_HAT_FRAC_BITS=2)." severity failure;
    assert (TOP_V_BITS = 4) report "TB: expected TOP_V_BITS=4 for W_INT_BITS=2 and t=2." severity failure;

    ------------------------------------------------------------------
    -- 1) Directed SELM sweep (init_mode=0) over all vhat values
    --    Also verify selection depends only on vhat (low bits ignored)
    ------------------------------------------------------------------
    init_mode <= '0';

    for vi in -8 to 7 loop
      for k in OFFS'range loop
        w_in <= W_ZERO;
        e_in <= w_fixed_t(make_v_for_vi(vi, OFFS(k)));
        wait for 1 ns;

        vexp := shift_left(w_in, 1) + e_in;
        vhxp := v_to_vhat(vexp);
        pexp := expected_p_from_vhat(vhxp);
        wexp := w_fixed_t(vexp - sd_to_w_fixed(pexp));

        assert v_out = vexp
          report "TB ERROR: V_out mismatch, vi=" & integer'image(vi)
          severity error;

        assert v_hat_s = vhxp
          report "TB ERROR: v_hat mismatch, vi=" & integer'image(vi)
          severity error;

        assert p_digit_s = pexp
          report "TB ERROR: p_digit mismatch, vi=" & integer'image(vi) &
                 " exp=" & integer'image(sd_to_integer(pexp)) &
                 " got=" & integer'image(sd_to_integer(p_digit_s))
          severity error;

        assert w_out = wexp
          report "TB ERROR: W_out mismatch, vi=" & integer'image(vi)
          severity error;

        assert is_valid_sd_digit(p_digit_s)
          report "TB ERROR: illegal p_digit encoding, vi=" & integer'image(vi)
          severity error;
      end loop;
    end loop;

    ------------------------------------------------------------------
    -- 2) Init-mode: p forced to 0 and w_next = v (no subtraction)
    ------------------------------------------------------------------
    init_mode <= '1';

    for vi in -8 to 7 loop
      w_in <= W_ZERO;
      e_in <= w_fixed_t(make_v_for_vi(vi, 0));
      wait for 1 ns;

      vexp := shift_left(w_in, 1) + e_in;
      vhxp := v_to_vhat(vexp);

      assert p_digit_s = SD_ZERO
        report "TB ERROR: init_mode did not force p_digit=0, vi=" & integer'image(vi)
        severity error;

      assert w_out = w_fixed_t(vexp)
        report "TB ERROR: init_mode W_out /= v, vi=" & integer'image(vi)
        severity error;

      assert v_out = vexp
        report "TB ERROR: init_mode V_out mismatch, vi=" & integer'image(vi)
        severity error;

      assert v_hat_s = vhxp
        report "TB ERROR: init_mode v_hat mismatch, vi=" & integer'image(vi)
        severity error;
    end loop;

    ------------------------------------------------------------------
    -- 3) Random stress (overflow-safe)
    ------------------------------------------------------------------
    for k in 1 to 3000 loop
      seed := next_seed(seed); wv := seed_to_w_fixed(seed);
      seed := next_seed(seed); ev := seed_to_w_fixed(seed);

      seed := next_seed(seed);
      if (seed mod 5) = 0 then
        init_mode <= '1';
      else
        init_mode <= '0';
      end if;

      w_in <= wv;
      e_in <= ev;
      wait for 1 ns;

      vexp := shift_left(wv, 1) + ev;
      vhxp := v_to_vhat(vexp);

      if init_mode = '1' then
        pexp := SD_ZERO;
        wexp := w_fixed_t(vexp);
      else
        pexp := expected_p_from_vhat(vhxp);
        wexp := w_fixed_t(vexp - sd_to_w_fixed(pexp));
      end if;

      assert v_out = vexp report "TB ERROR: V_out mismatch (random) k=" & integer'image(k) severity error;
      assert v_hat_s = vhxp report "TB ERROR: v_hat mismatch (random) k=" & integer'image(k) severity error;
      assert p_digit_s = pexp report "TB ERROR: p_digit mismatch (random) k=" & integer'image(k) severity error;
      assert w_out = wexp report "TB ERROR: W_out mismatch (random) k=" & integer'image(k) severity error;
      assert is_valid_sd_digit(p_digit_s) report "TB ERROR: illegal p_digit (random) k=" & integer'image(k) severity error;
    end loop;

    report "TB PASSED: msdf_mul_state_update_r2 OK." severity note;
    wait;
  end process;

end architecture;
