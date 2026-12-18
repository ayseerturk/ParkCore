-- UT-TIC: tick periyodu, darbe genişliği, reset. Geçersiz generic'lerle de kullanılır.

library ieee;
use ieee.std_logic_1164.all;

library std;
use std.env.all;

use work.tb_support_pkg.all;

entity tb_tick_generator is
  generic (
    G_CLK_HZ     : integer := 5000;   -- düz integer, böylece geçersiz değerler DUT'a ulaşır
    G_FORCE_FAIL : boolean := false
  );
end entity tb_tick_generator;

architecture sim of tb_tick_generator is
  constant C_PERIOD : time := 1 sec / G_CLK_HZ;
  signal clk  : std_logic := '0';
  signal rst  : std_logic := '1';
  signal tick : std_logic;
begin
  clk <= not clk after C_PERIOD / 2;

  dut : entity work.tick_generator
    generic map (G_CLK_HZ => G_CLK_HZ)
    port map (clk => clk, rst => rst, tick => tick);

  p_main : process
    variable checks      : natural := 0;
    variable high_clocks : natural := 0;
    variable run_length  : natural := 0;
    variable longest_run : natural := 0;
  begin
    for i in 1 to 5 loop
      wait until rising_edge(clk);
      wait for C_PERIOD / 4;
      check(checks, tick = '0', "UT-TIC-01", "no tick during reset");
    end loop;

    rst <= '0';
    -- Tam 20 ms içinde tam 20 tick olmalıdır.
    for i in 1 to 20 * (G_CLK_HZ / 1000) loop
      wait until rising_edge(clk);
      wait for C_PERIOD / 4;
      if tick = '1' then
        high_clocks := high_clocks + 1;
        run_length  := run_length + 1;
      else
        run_length  := 0;
      end if;
      if run_length > longest_run then
        longest_run := run_length;
      end if;
    end loop;
    check(checks, high_clocks = 20, "UT-TIC-02",
          "20 ticks in 20 ms, got " & integer'image(high_clocks));
    if G_CLK_HZ > 1000 then
      check(checks, longest_run = 1, "UT-TIC-03", "a tick lasts one clock");
    else
      check(checks, longest_run = 20, "UT-TIC-03", "at 1 kHz the tick is always high");
    end if;

    check(checks, not G_FORCE_FAIL, "FORCED", "intentional failure");
    report_pass("tb_tick_generator", checks);
    stop;
    wait;
  end process p_main;
end architecture sim;
