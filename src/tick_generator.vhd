-- Her milisaniyede bir clock süren bir tick. Tasarımdaki bütün zamanlayıcılar bu tick'i
-- sayar; bu yüzden hiçbir lojik bölünmüş bir clock ile clock'lanmaz.

library ieee;
use ieee.std_logic_1164.all;

use work.parkcore_pkg.all;

entity tick_generator is
  generic (
    G_CLK_HZ : t_clk_hz := 100_000_000   -- 1000'in katı olmalı
  );
  port (
    clk  : in  std_logic;
    rst  : in  std_logic;
    tick : out std_logic
  );
end entity tick_generator;

architecture rtl of tick_generator is
  constant C_CLOCKS_PER_MS : positive := G_CLK_HZ / 1000;

  signal clock_count : integer range 0 to C_CLOCKS_PER_MS - 1 := 0;
begin

  assert G_CLK_HZ mod 1000 = 0
    report "tick_generator: G_CLK_HZ must be a multiple of 1000"
    severity failure;

  p_tick : process (clk)
  begin
    if rising_edge(clk) then
      if rst = '1' then
        clock_count <= 0;
        tick        <= '0';
      elsif clock_count = C_CLOCKS_PER_MS - 1 then
        clock_count <= 0;
        tick        <= '1';
      else
        clock_count <= clock_count + 1;
        tick        <= '0';
      end if;
    end if;
  end process p_tick;

end architecture rtl;
