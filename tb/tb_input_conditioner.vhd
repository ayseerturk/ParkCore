-- UT-CON: synchronizer gecikmesi, filtre süresi, glitch reddi, reset değeri.
-- Sınırlar spesifikasyondan gelir: bir değişiklik N-1 ms'den fazla ve en fazla N ms
-- sonra, artı synchronizer clock'ları kadar sonra kabul edilir.

library ieee;
use ieee.std_logic_1164.all;

library std;
use std.env.all;

use work.tb_support_pkg.all;

entity tb_input_conditioner is
  generic (
    G_CLK_HZ     : integer := 4000;
    G_FILTER_MS  : integer := 5;
    G_FORCE_FAIL : boolean := false
  );
end entity tb_input_conditioner;

architecture sim of tb_input_conditioner is
  constant C_PERIOD : time := 1 sec / G_CLK_HZ;
  constant C_FILTER : time := G_FILTER_MS * 1 ms;
  constant C_MARGIN : time := 4 * C_PERIOD;    -- synchronizer artı örnekleme
  signal clk       : std_logic := '0';
  signal rst       : std_logic := '1';
  signal tick      : std_logic;
  signal async_in  : std_logic_vector(1 downto 0) := "00";
  signal sync_out  : std_logic_vector(1 downto 0);
  signal level_in  : std_logic_vector(0 downto 0) := "0";
  signal level_out : std_logic_vector(0 downto 0);
begin
  clk <= not clk after C_PERIOD / 2;

  ticks : entity work.tick_generator
    generic map (G_CLK_HZ => G_CLK_HZ)
    port map (clk => clk, rst => rst, tick => tick);

  dut : entity work.input_conditioner
    generic map (G_WIDTH => 2, G_FILTER_MS => G_FILTER_MS, G_RESET_VALUE => '1')
    port map (clk => clk, rst => rst, tick => tick, async_in => async_in, sync_out => sync_out);

  dut_level : entity work.input_conditioner
    generic map (G_WIDTH => 1, G_FILTER_MS => 0, G_RESET_VALUE => '0')
    port map (clk => clk, rst => rst, tick => tick, async_in => level_in, sync_out => level_out);

  p_main : process
    variable checks : natural := 0;
    variable start  : time;
    variable delay  : time;
  begin
    -- UT-CON-03: girişler ters seviyedeyken de reset değerleri
    level_in <= "1";
    wait for 10 * C_PERIOD;
    check(checks, sync_out = "11", "UT-CON-03", "sensors read occupied in reset");
    check(checks, level_out = "0", "UT-CON-03", "emergency reads inactive in reset");
    level_in <= "0";
    wait for 3 * C_PERIOD;
    wait until rising_edge(clk);
    rst   <= '0';
    start := now;
    wait until sync_out = "00" for C_FILTER + 10 * C_PERIOD;
    delay := now - start;
    check(checks, sync_out = "00", "UT-CON-03", "clears after reset when inputs are clear");
    check(checks, delay > (G_FILTER_MS - 1) * 1 ms, "UT-CON-03",
          "not before the filter time: " & time'image(delay));
    wait for 5 ms;

    -- UT-CON-02: clock ve tick'e göre birçok fazda kararlı değişiklikler
    for phase in 0 to 15 loop
      wait for (phase * C_PERIOD) / 7 + 1 us;
      start       := now;
      async_in(0) <= not async_in(0);
      wait on sync_out for C_FILTER + C_MARGIN;
      delay := now - start;
      check(checks, sync_out(0) = async_in(0), "UT-CON-02", "stable change accepted in time");
      check(checks, delay > (G_FILTER_MS - 1) * 1 ms, "UT-CON-02",
            "accepted too early: " & time'image(delay));
      check(checks, sync_out(1) = '0', "UT-CON-02", "the other bit is unaffected");
      wait for 2 * C_FILTER;
      check(checks, sync_out(0) = async_in(0), "UT-CON-02", "exactly one change");
    end loop;

    if G_FILTER_MS > 1 then
      -- UT-CON-01: en fazla N-1 ms süren bir darbe hiçbir zaman geçmez
      for phase in 0 to 15 loop
        wait for (phase * C_PERIOD) / 5 + 1 us;
        async_in(1) <= '1';
        wait for (G_FILTER_MS - 1) * 1 ms;
        async_in(1) <= '0';
        wait for 2 * C_FILTER;
        check(checks, sync_out(1)'last_event > 2 * C_FILTER, "UT-CON-01", "glitch rejected");
      end loop;

      -- UT-CON-04: sıçrayan bir kenar tek bir temiz değişiklik verir
      for i in 1 to 12 loop
        async_in(1) <= not async_in(1);
        wait for 2 * C_PERIOD + 3 us;
        check(checks, sync_out(1) = '0', "UT-CON-04", "no change while bouncing");
      end loop;
      async_in(1) <= '1';
      wait until sync_out(1) = '1' for C_FILTER + C_MARGIN;
      check(checks, sync_out(1) = '1', "UT-CON-04", "accepted after bouncing stops");
    end if;

    -- UT-CON-05: yalnızca synchronizer olan yol iki clock kenarı sürer
    level_in <= "1";
    start    := now;
    wait until level_out = "1" for 10 * C_PERIOD;
    delay := now - start;
    check(checks, level_out = "1" and delay > C_PERIOD and delay <= 2 * C_PERIOD,
          "UT-CON-05", "emergency path latency " & time'image(delay));

    check(checks, not G_FORCE_FAIL, "FORCED", "intentional failure");
    report_pass("tb_input_conditioner", checks);
    stop;
    wait;
  end process p_main;
end architecture sim;
