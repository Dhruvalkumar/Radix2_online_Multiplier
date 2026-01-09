library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

entity sd_digit_fifo_r2 is
  generic (
    DEPTH : integer := 16
  );
  port (
    clk   : in  std_logic;
    rst_n : in  std_logic; -- active-low synchronous reset
    ce    : in  std_logic;

    push  : in  std_logic;
    din   : in  sd_digit_t;

    pop   : in  std_logic;
    dout  : out sd_digit_t;

    empty : out std_logic;
    full  : out std_logic;
    count : out integer range 0 to DEPTH;

    push_ok : out std_logic; -- 1-cycle pulse when push accepted
    pop_ok  : out std_logic  -- 1-cycle pulse when pop accepted
  );
end entity;

architecture rtl of sd_digit_fifo_r2 is

  type mem_t is array(0 to DEPTH-1) of sd_digit_t;
  signal mem : mem_t := (others => SD_ZERO);

  signal rd_ptr  : integer range 0 to DEPTH-1 := 0;
  signal wr_ptr  : integer range 0 to DEPTH-1 := 0;
  signal cnt_r   : integer range 0 to DEPTH   := 0;

  signal dout_r    : sd_digit_t := SD_ZERO;
  signal push_ok_r : std_logic := '0';
  signal pop_ok_r  : std_logic := '0';

  function inc_ptr(p : integer) return integer is
  begin
    if p = (DEPTH-1) then
      return 0;
    else
      return p + 1;
    end if;
  end function;

begin

  dout    <= dout_r;
  count   <= cnt_r;

  empty <= '1' when cnt_r = 0     else '0';
  full  <= '1' when cnt_r = DEPTH else '0';

  push_ok <= push_ok_r;
  pop_ok  <= pop_ok_r;

  process(clk)
    variable pop_ok_v  : std_logic;
    variable push_ok_v : std_logic;

    variable rd_n   : integer;
    variable wr_n   : integer;
    variable cnt_n  : integer;

    variable wr_addr_used : integer;
    variable wrote_front  : boolean;
  begin
    if rising_edge(clk) then

      -- pulses never stick
      push_ok_r <= '0';
      pop_ok_r  <= '0';

      if rst_n = '0' then
        rd_ptr <= 0;
        wr_ptr <= 0;
        cnt_r  <= 0;
        dout_r <= SD_ZERO;

      else
        if ce = '1' then

          -- pop acceptance depends on CURRENT count
          if (pop = '1') and (cnt_r > 0) then
            pop_ok_v := '1';
          else
            pop_ok_v := '0';
          end if;

          -- push acceptance: normal if not full, or allowed when full if also popping
          if (push = '1') and ((cnt_r < DEPTH) or (pop_ok_v = '1')) then
            push_ok_v := '1';
          else
            push_ok_v := '0';
          end if;

          rd_n  := rd_ptr;
          wr_n  := wr_ptr;
          cnt_n := cnt_r;

          wrote_front := false;
          wr_addr_used := wr_n;

          -- POP first
          if pop_ok_v = '1' then
            rd_n  := inc_ptr(rd_n);
            cnt_n := cnt_n - 1;
          end if;

          -- PUSH second
          if push_ok_v = '1' then
            -- write at current wr_n (before increment)
            mem(wr_n) <= din;
            wr_addr_used := wr_n;
            wr_n  := inc_ptr(wr_n);
            cnt_n := cnt_n + 1;

            -- if the write lands exactly on the NEW read pointer, it becomes the new front
            if wr_addr_used = rd_n then
              wrote_front := true;
            end if;
          end if;

          -- commit state
          rd_ptr <= rd_n;
          wr_ptr <= wr_n;
          cnt_r  <= cnt_n;

          -- commit pulses
          push_ok_r <= push_ok_v;
          pop_ok_r  <= pop_ok_v;

          -- update peek output
          if cnt_n = 0 then
            dout_r <= SD_ZERO;
          else
            if wrote_front then
              dout_r <= din;               -- new front is what we just wrote
            else
              dout_r <= mem(rd_n);         -- front already exists in memory
            end if;
          end if;

        end if; -- ce
      end if; -- rst
    end if; -- rising edge
  end process;

end architecture;
