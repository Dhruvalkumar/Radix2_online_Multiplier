library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;
use work.msdf_mul_pkg_r2_tb.all;

entity tb_sd_digit_fifo_r2 is
end entity;

architecture tb of tb_sd_digit_fifo_r2 is
  constant CLK_PERIOD : time := 10 ns;
  constant DEPTH_C    : integer := 8;

  signal clk   : std_logic := '0';
  signal rst_n : std_logic := '0';
  signal ce    : std_logic := '1';

  signal push  : std_logic := '0';
  signal pop   : std_logic := '0';
  signal din   : sd_digit_t := SD_ZERO;

  signal dout    : sd_digit_t;
  signal empty   : std_logic;
  signal full    : std_logic;
  signal count   : integer range 0 to DEPTH_C;
  signal push_ok : std_logic;
  signal pop_ok  : std_logic;

  type int_q_t is array(0 to 1023) of integer;

begin
  clk <= not clk after CLK_PERIOD/2;

  dut : entity work.sd_digit_fifo_r2
    generic map ( DEPTH => DEPTH_C )
    port map (
      clk     => clk,
      rst_n   => rst_n,
      ce      => ce,
      push    => push,
      din     => din,
      pop     => pop,
      dout    => dout,
      empty   => empty,
      full    => full,
      count   => count,
      push_ok => push_ok,
      pop_ok  => pop_ok
    );

  stim : process
    variable head : integer := 0;
    variable tail : integer := 0;
    variable used : integer := 0;

    variable qv : int_q_t := (others => 0);

    variable seed : integer := 12345;

    function next_seed(s : integer) return integer is
    begin
      return (s * 1103515245 + 12345) mod 2147483647;
    end function;

    function rand3(s : integer) return integer is
    begin
      return (s mod 3) - 1; -- -1,0,+1
    end function;

    procedure tick is
    begin
      wait until rising_edge(clk);
      wait for 1 ns;
    end procedure;

    procedure reset_all is
    begin
      rst_n <= '0';
      ce    <= '1';
      push  <= '0';
      pop   <= '0';
      din   <= SD_ZERO;
      tick; tick;
      rst_n <= '1';
      tick;

      head := 0; tail := 0; used := 0;
    end procedure;

    procedure model_push(v : integer) is
    begin
      qv(tail) := v;
      tail := tail + 1;
      used := used + 1;
    end procedure;

    procedure model_pop(exp_v : out integer) is
    begin
      exp_v := qv(head);
      head := head + 1;
      used := used - 1;
    end procedure;

    variable exp_pop  : integer;
    variable got      : integer;

    variable ce_mode  : integer;
    variable ce_en    : std_logic;

    variable act_push : std_logic;
    variable act_pop  : std_logic;
    variable di       : integer;

    -- expected accepts (TB model of DUT contract)
    variable exp_pop_ok  : std_logic;
    variable exp_push_ok : std_logic;

  begin
    reset_all;

    -- basic fill
    for i in 1 to DEPTH_C loop
      push <= '1';
      pop  <= '0';
      din  <= to_sd_digit(((i mod 3) - 1));
      tick;

      if push_ok = '1' then
        model_push(sd_to_integer(din));
      end if;

      if used /= count then
        assert false report "TB ERROR: count mismatch in fill" severity failure;
      end if;
    end loop;

    if full /= '1' then
      assert false report "TB ERROR: full not asserted after fill" severity failure;
    end if;

    -- basic drain
    for i in 1 to DEPTH_C loop
      push <= '0';
      pop  <= '1';
      tick;

      if pop_ok = '1' then
        model_pop(exp_pop);
      end if;

      if used /= count then
        assert false report "TB ERROR: count mismatch in drain" severity failure;
      end if;
    end loop;

    if empty /= '1' then
      assert false report "TB ERROR: empty not asserted after drain" severity failure;
    end if;

    -- random stress with ce stalls
    for k in 1 to 500 loop
      seed := next_seed(seed);
      ce_mode := seed mod 4;
      if ce_mode = 0 then ce_en := '0'; else ce_en := '1'; end if;
      ce <= ce_en;

      seed := next_seed(seed);
      if (seed mod 3) /= 0 then act_push := '1'; else act_push := '0'; end if;

      seed := next_seed(seed);
      if (seed mod 3) = 0 then act_pop := '1'; else act_pop := '0'; end if;

      di := rand3(seed);
      din <= to_sd_digit(di);

      push <= act_push;
      pop  <= act_pop;

      -- expected accept logic based on CURRENT used count (pre-cycle)
      if (ce_en = '1') and (act_pop = '1') and (used > 0) then
        exp_pop_ok := '1';
      else
        exp_pop_ok := '0';
      end if;

      -- push allowed if not full OR full-but-popping-same-cycle
      if (ce_en = '1') and (act_push = '1') and ((used < DEPTH_C) or (exp_pop_ok = '1')) then
        exp_push_ok := '1';
      else
        exp_push_ok := '0';
      end if;

      -- peek check BEFORE tick: if we are popping and non-empty, dout must equal model front
      if exp_pop_ok = '1' then
        got := sd_to_integer(dout);
        if got /= qv(head) then
          assert false report "TB ERROR: peek/dout mismatch vs model front" severity failure;
        end if;
      end if;

      tick;

      -- pulses must match expected accept conditions (THIS is the real “not stuck” check)
      if push_ok /= exp_push_ok then
        assert false report "TB ERROR: push_ok mismatch vs expected accept" severity failure;
      end if;
      if pop_ok /= exp_pop_ok then
        assert false report "TB ERROR: pop_ok mismatch vs expected accept" severity failure;
      end if;

      -- additionally: if ce=0, pulses must be 0
      if ce_en = '0' then
        if (push_ok /= '0') or (pop_ok /= '0') then
          assert false report "TB ERROR: ok pulse asserted while ce=0" severity failure;
        end if;
      end if;

      -- update model on accepted ops (order: pop then push like DUT)
      if exp_pop_ok = '1' then
        model_pop(exp_pop);
      end if;
      if exp_push_ok = '1' then
        model_push(di);
      end if;

      if used /= count then
        assert false report "TB ERROR: count mismatch in random stress" severity failure;
      end if;

      -- optional: empty/full sanity after update
      if (used = 0) and (empty /= '1') then
        assert false report "TB ERROR: empty flag wrong" severity failure;
      end if;
      if (used = DEPTH_C) and (full /= '1') then
        assert false report "TB ERROR: full flag wrong" severity failure;
      end if;

    end loop;

    report "TB PASSED: sd_digit_fifo_r2 ordering + count + accept pulses + ce-stall behavior OK"
      severity note;

    wait;
  end process;

end architecture;
