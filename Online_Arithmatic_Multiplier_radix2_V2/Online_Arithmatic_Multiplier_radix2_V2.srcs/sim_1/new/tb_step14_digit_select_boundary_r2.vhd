-- ============================================================
-- Step 14 (VHDL) : Exhaustive digit-select boundary TB (radix-2, SELM)
--
-- Goal:
--   Drive all legal v_hat values in the expected range [-8..7]
--   and verify digit-select output matches SELM interval table
--   exactly at boundaries.
--
-- Expected mapping (your current SELM thresholds, scaled int domain):
--   v_hat in [-8 .. -3]  => p = -1
--   v_hat in [-2 ..  1]  => p =  0
--   v_hat in [ 2 ..  7]  => p = +1
--
-- This catches off-by-one inequality mistakes that random tests miss.
--
-- Notes:
-- - Assumes entity: work.msdf_mul_digit_select_r2
-- - Assumes it is combinational with exactly two ports:
--     (v_hat_in : in v_hat_t; p_out : out sd_digit_t)
--   If your port names differ, positional port map still works as long
--   as the port ORDER is (v_hat, p_digit).
-- ============================================================

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;
use work.msdf_mul_pkg_r2_tb.all; -- sd_to_integer / to_sd_digit helpers

entity tb_step14_digit_select_boundary_r2 is
end entity;

architecture tb of tb_step14_digit_select_boundary_r2 is

  signal v_hat_s : v_hat_t := (others => '0');
  signal p_s     : sd_digit_t;

begin

  -- Digit-select under test
  u_ds : entity work.msdf_mul_digit_select_r2
    port map (
      v_hat_s,  -- input
      p_s       -- output
    );

  stim : process
    variable got_i : integer;
    variable exp_i : integer;

    procedure check_one(vh : integer) is
    begin
      v_hat_s <= to_signed(vh, v_hat_s'length);
      wait for 1 ns; -- allow comb settle

      got_i := sd_to_integer(p_s);

      if vh >= 2 then
        exp_i := 1;
      elsif vh <= -3 then
        exp_i := -1;
      else
        exp_i := 0;
      end if;

      assert got_i = exp_i
        report "STEP14 TB ERROR: digit-select mismatch" &
               " v_hat=" & integer'image(vh) &
               " exp=" & integer'image(exp_i) &
               " got=" & integer'image(got_i)
        severity failure;
    end procedure;

  begin
    report "========================================" severity note;
    report "STEP14 DIGIT-SELECT BOUNDARY TB START" severity note;
    report "Testing v_hat in [-8..7] against SELM table boundaries." severity note;
    report "========================================" severity note;

    -- Exhaustive sweep of the legal range
    for vh in -8 to 7 loop
      check_one(vh);
    end loop;

    -- Explicit boundary re-check (the most important points)
    check_one(-8);
    check_one(-3);
    check_one(-2);
    check_one(1);
    check_one(2);
    check_one(7);

    report "TB PASSED: STEP14 digit-select boundaries match SELM table for all v_hat in [-8..7]"
      severity note;

    wait;
  end process;

end architecture;
