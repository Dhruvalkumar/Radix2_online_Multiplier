library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;
use work.msdf_mul_pkg_r2_tb.all;

entity tb_msdf_mul_residual_r2 is
end entity;

architecture tb of tb_msdf_mul_residual_r2 is
  signal w_in  : w_fixed_t := (others => '0');
  signal e_in  : w_fixed_t := (others => '0');
  signal v_out : v_fixed_t;
  signal v_hat : v_hat_t;

  -- Deterministic PRNG step (Vivado-safe)
  function next_seed(s : integer) return integer is
  begin
    return (s * 17 + 5) mod 65521;
  end function;

  -- Safe magnitude selection:
  -- If |w| <= B and |e| <= B then |2w + e| <= 3B.
  -- To avoid overflow in N-bit signed: 3B <= 2^(N-1)-1.
  function safe_bound return integer is
    variable maxmag : integer;
  begin
    assert W_TOTAL_BITS <= 30
      report "TB: W_TOTAL_BITS too large for integer pow() safety in this TB."
      severity failure;

    maxmag := (2 ** (W_TOTAL_BITS-1) - 1) / 3;
    if maxmag < 2 then
      maxmag := 2;
    end if;
    return maxmag;
  end function;

  -- Map a seed to a signed fixed-point value within [-B, +B]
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

  -- Expected vhat extraction (independent of v_to_vhat)
  function expected_vhat(v : v_fixed_t) return v_hat_t is
    constant MSB : integer := W_TOTAL_BITS - 1;
    constant LSB : integer := W_FRAC_BITS - V_HAT_FRAC_BITS;
  begin
    return v(MSB downto LSB); -- signed slice -> v_hat_t
  end function;

  -- IMPORTANT: Vivado likes signal assignments in procedures only if signals are passed as "signal" parameters.
  procedure drive_and_check(
    signal w_sig  : out w_fixed_t;
    signal e_sig  : out w_fixed_t;
    signal v_sig  : in  v_fixed_t;
    signal vh_sig : in  v_hat_t;
    wv : w_fixed_t;
    ev : w_fixed_t;
    tag : string
  ) is
    variable v_wide : signed(W_TOTAL_BITS downto 0);
    variable vexp   : v_fixed_t;
    variable vh_exp : v_hat_t;
  begin
    w_sig <= wv;
    e_sig <= ev;
    wait for 1 ns;

    -- compute expected in one extra bit to verify "no overflow" assumption
    v_wide := shift_left(resize(wv, W_TOTAL_BITS+1), 1) + resize(ev, W_TOTAL_BITS+1);
    vexp   := resize(v_wide, W_TOTAL_BITS);
    vh_exp := expected_vhat(vexp);

    -- sanity: ensure no overflow occurred (discarded top bit must match sign)
    assert v_wide(W_TOTAL_BITS) = vexp(W_TOTAL_BITS-1)
      report "TB ERROR: overflow/wrap detected in " & tag
      severity failure;

    assert v_sig = vexp
      report "TB ERROR: V_out mismatch in " & tag
      severity error;

    assert vh_sig = vh_exp
      report "TB ERROR: v_hat mismatch in " & tag
      severity error;

    -- also ensure package extractor matches our independent slice
    assert v_to_vhat(vexp) = vh_exp
      report "TB ERROR: package v_to_vhat mismatch in " & tag
      severity error;
  end procedure;

begin
  dut : entity work.msdf_mul_residual_r2
    port map (
      W_in  => w_in,
      E_in  => e_in,
      V_out => v_out,
      v_hat => v_hat
    );

  stim : process
    variable seed : integer := 11;
    variable wv   : w_fixed_t;
    variable ev   : w_fixed_t;
    variable i    : integer;
  begin
    -- Parameter sanity
    assert V_HAT_FRAC_BITS = 2
      report "TB: expected V_HAT_FRAC_BITS=2."
      severity failure;

    assert W_FRAC_BITS >= V_HAT_FRAC_BITS
      report "TB: W_FRAC_BITS must be >= V_HAT_FRAC_BITS."
      severity failure;

    ------------------------------------------------------------------
    -- Theory-aligned directed tests:
    -- Use w=0 so v = E exactly.
    -- Check vhat_scaled = vhat * 2^t hits known SELM boundary integers.
    ------------------------------------------------------------------
    drive_and_check(w_in, e_in, v_out, v_hat, W_ZERO, int_to_w_fixed(-2), "v=-2.0 (scaled -8)");
    assert to_integer(v_hat) = -8
      report "TB ERROR: vhat_scaled expected -8 for v=-2.0"
      severity error;

    drive_and_check(w_in, e_in, v_out, v_hat, W_ZERO, frac_to_w_fixed(-3, 4), "v=-0.75 (scaled -3)");
    assert to_integer(v_hat) = -3
      report "TB ERROR: vhat_scaled expected -3 for v=-0.75"
      severity error;

    drive_and_check(w_in, e_in, v_out, v_hat, W_ZERO, frac_to_w_fixed(-1, 2), "v=-0.5 (scaled -2)");
    assert to_integer(v_hat) = -2
      report "TB ERROR: vhat_scaled expected -2 for v=-0.5"
      severity error;

    drive_and_check(w_in, e_in, v_out, v_hat, W_ZERO, frac_to_w_fixed(1, 4), "v=0.25 (scaled 1)");
    assert to_integer(v_hat) = 1
      report "TB ERROR: vhat_scaled expected 1 for v=0.25"
      severity error;

    drive_and_check(w_in, e_in, v_out, v_hat, W_ZERO, frac_to_w_fixed(1, 2), "v=0.5 (scaled 2)");
    assert to_integer(v_hat) = 2
      report "TB ERROR: vhat_scaled expected 2 for v=0.5"
      severity error;

    drive_and_check(w_in, e_in, v_out, v_hat, W_ZERO, frac_to_w_fixed(7, 4), "v=1.75 (scaled 7)");
    assert to_integer(v_hat) = 7
      report "TB ERROR: vhat_scaled expected 7 for v=1.75"
      severity error;

    ------------------------------------------------------------------
    -- Basic sign cases
    ------------------------------------------------------------------
    drive_and_check(w_in, e_in, v_out, v_hat, to_signed( 1234, W_TOTAL_BITS), to_signed( 321, W_TOTAL_BITS), "pos/pos");
    drive_and_check(w_in, e_in, v_out, v_hat, to_signed(-2345, W_TOTAL_BITS), to_signed( 777, W_TOTAL_BITS), "neg/pos");
    drive_and_check(w_in, e_in, v_out, v_hat, to_signed(-1111, W_TOTAL_BITS), to_signed(-2222, W_TOTAL_BITS), "neg/neg");

    ------------------------------------------------------------------
    -- Intensive randomized tests (overflow-safe)
    ------------------------------------------------------------------
    for i in 1 to 2000 loop
      seed := next_seed(seed); wv := seed_to_w_fixed(seed);
      seed := next_seed(seed); ev := seed_to_w_fixed(seed);

      drive_and_check(w_in, e_in, v_out, v_hat, wv, ev, "random i=" & integer'image(i));
    end loop;

    report "TB PASSED: msdf_mul_residual_r2 (V-step + vhat extraction) OK."
      severity note;

    wait;
  end process;
end architecture;
