-- UT-STA-01: gösterilebilen her toplam. Beklenen seviye gereksinim metninden çapraz çarpımla
-- türetilir; varsayılan yapılandırma ayrıca
-- elle yazılmış değerlerle de karşılaştırılır.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library std;
use std.env.all;

use work.parkcore_pkg.all;
use work.tb_support_pkg.all;

entity tb_occupancy_status is
  generic (
    G_FLOORS     : integer := 3;
    G_CAPACITY   : integer := 10;
    G_FORCE_FAIL : boolean := false
  );
end entity tb_occupancy_status;

architecture sim of tb_occupancy_status is
  constant C_WIDTH   : positive := total_count_width(G_FLOORS, G_CAPACITY);
  constant C_NOMINAL : positive := G_FLOORS * G_CAPACITY;

  signal total   : unsigned(C_WIDTH - 1 downto 0) := (others => '0');
  signal percent : unsigned(6 downto 0);
  signal level   : std_logic_vector(1 downto 0);
  signal full    : std_logic;
begin
  dut : entity work.occupancy_status
    generic map (G_FLOORS => G_FLOORS, G_FLOOR_CAPACITY => G_CAPACITY)
    port map (total_count => total, occupancy_percent => percent,
              occupancy_level => level, garage_full => full);

  p_main : process
    variable checks   : natural := 0;
    variable expected : std_logic_vector(1 downto 0);
    variable p        : natural;

    type t_row is record
      count, percent : natural;
      level          : std_logic_vector(1 downto 0);
      full           : std_logic;
    end record t_row;
    type t_rows is array (natural range <>) of t_row;
    -- 3 kat x 10, elle yazılmış
    constant C_ROWS : t_rows := (
      (0, 0, "00", '0'),   (1, 3, "00", '0'),   (14, 46, "00", '0'), (15, 50, "01", '0'),
      (16, 53, "01", '0'), (23, 76, "01", '0'), (24, 80, "10", '0'), (25, 83, "10", '0'),
      (29, 96, "10", '0'), (30, 100, "11", '1'), (31, 100, "11", '1'), (63, 100, "11", '1'));
  begin
    for count in 0 to 2 ** C_WIDTH - 1 loop
      total <= to_unsigned(count, C_WIDTH);
      wait for 10 ns;
      p := to_integer(percent);
      if count >= C_NOMINAL then
        check(checks, p = 100, "UT-STA-01", "percent is limited to 100");
      else
        check(checks, p * C_NOMINAL <= count * 100 and (p + 1) * C_NOMINAL > count * 100,
              "UT-STA-01", "percent is rounded down, count " & integer'image(count));
      end if;
      if count >= C_NOMINAL then
        expected := "11";
      elsif 10 * count >= 8 * C_NOMINAL then
        expected := "10";
      elsif 2 * count >= C_NOMINAL then
        expected := "01";
      else
        expected := "00";
      end if;
      check(checks, level = expected, "UT-STA-01", "level at count " & integer'image(count));
      check(checks, (full = '1') = (count >= C_NOMINAL), "UT-STA-01",
            "full at count " & integer'image(count));
    end loop;

    if G_FLOORS = 3 and G_CAPACITY = 10 then
      for i in C_ROWS'range loop
        total <= to_unsigned(C_ROWS(i).count, C_WIDTH);
        wait for 10 ns;
        check(checks, percent = C_ROWS(i).percent and level = C_ROWS(i).level
              and full = C_ROWS(i).full, "UT-STA-01",
              "written value for count " & integer'image(C_ROWS(i).count));
      end loop;
    end if;

    check(checks, not G_FORCE_FAIL, "FORCED", "intentional failure");
    report_pass("tb_occupancy_status", checks);
    stop;
    wait;
  end process p_main;
end architecture sim;
