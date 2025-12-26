library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

entity msdf_mul_otfc_recon_r2 is
    generic (
        CA_BITS    : integer := 28;
        MAX_DIGITS : integer := 256
    );
    port (
        clk         : in  std_logic;
        rst_n       : in  std_logic;   -- active-low synchronous reset
        ce          : in  std_logic;

        start       : in  std_logic;   -- pulse to clear reconstructor for a new stream

        in_valid    : in  std_logic;   -- accept digit when '1'
        d_in        : in  sd_digit_t;  -- {-1,0,+1} digit stream (MSD-first, fractional)

        recon_out   : out w_fixed_t;   -- scaled by 2^W_FRAC_BITS
        out_valid   : out std_logic;   -- 1-cycle pulse when recon_out updates
        digit_count : out integer range 0 to MAX_DIGITS
    );
end entity;

architecture rtl of msdf_mul_otfc_recon_r2 is

    subtype ca_hat_t is signed(CA_BITS-1 downto 0);

    signal hat_r   : ca_hat_t := (others => '0');
    signal len_r   : integer range 0 to MAX_DIGITS := 0;

    signal recon_r : w_fixed_t := (others => '0');
    signal vld_r   : std_logic := '0';

    -- recon = (hat / 2^len) * 2^W_FRAC_BITS = hat * 2^(W_FRAC_BITS - len)
    function hat_to_w_fixed(hat : ca_hat_t; len : integer) return w_fixed_t is
        variable scaled : ca_hat_t;
        variable sh     : integer;
    begin
        if len <= 0 then
            return (others => '0');
        end if;

        if len <= W_FRAC_BITS then
            sh     := W_FRAC_BITS - len;
            scaled := shift_left(hat, sh);
        else
            sh     := len - W_FRAC_BITS;
            scaled := shift_right(hat, sh);
        end if;

        return resize(scaled, W_TOTAL_BITS);
    end function;

begin

    recon_out   <= recon_r;
    out_valid   <= vld_r;
    digit_count <= len_r;

    process(clk)
        variable di    : integer;
        variable hat_n : ca_hat_t;
        variable len_n : integer;
    begin
        if rising_edge(clk) then

            -- True pulse even when ce=0 (never “sticks”)
            vld_r <= '0';

            if rst_n = '0' then
                hat_r   <= (others => '0');
                len_r   <= 0;
                recon_r <= (others => '0');
                vld_r   <= '0';

            elsif ce = '1' then

                if start = '1' then
                    hat_r   <= (others => '0');
                    len_r   <= 0;
                    recon_r <= (others => '0');
                    vld_r   <= '0';

                elsif in_valid = '1' then

                    -- synthesis translate_off
                    assert is_valid_sd_digit(d_in)
                        report "msdf_mul_otfc_recon_r2: illegal sd digit encoding"
                        severity failure;
                    -- synthesis translate_on

                    if len_r < MAX_DIGITS then
                        di    := sd_to_integer(d_in);
                        hat_n := shift_left(hat_r, 1) + to_signed(di, CA_BITS);
                        len_n := len_r + 1;

                        hat_r   <= hat_n;
                        len_r   <= len_n;
                        recon_r <= hat_to_w_fixed(hat_n, len_n);
                        vld_r   <= '1';
                    end if;

                end if;
            end if;
        end if;
    end process;

end architecture;
