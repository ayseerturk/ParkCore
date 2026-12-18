-- Toplam sayı için doluluk yüzdesi, dört kademeli seviye ve dolu bayrağı.
-- Tamamen kombinasyoneldir. Yüzdeler tasarım derlenirken hesaplanır ve sabit bir
-- tabloda saklanır; bu yüzden donanımda çarpıcı ya da bölücü gerekmez.
-- Nominal kapasitenin üstünde çıkışlar %100'de, seviye "dolu"da kalır.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.parkcore_pkg.all;

entity occupancy_status is
  generic (
    G_FLOORS         : t_floors         := 3;
    G_FLOOR_CAPACITY : t_floor_capacity := 10
  );
  port (
    total_count       : in  unsigned(total_count_width(G_FLOORS, G_FLOOR_CAPACITY) - 1 downto 0);
    occupancy_percent : out unsigned(C_PERCENT_W - 1 downto 0);           -- 0-100, aşağı yuvarlanmış
    occupancy_level   : out std_logic_vector(1 downto 0);   -- parkcore_pkg içindeki C_LEVEL_* sabitleri
    garage_full       : out std_logic
  );
end entity occupancy_status;

architecture rtl of occupancy_status is
  constant C_CAPACITY : positive := G_FLOORS * G_FLOOR_CAPACITY;

  type t_percent_table is array (0 to C_CAPACITY) of natural range 0 to 100;

  function build_percent_table return t_percent_table is
    variable result : t_percent_table;
  begin
    for count in result'range loop
      result(count) := (count * 100) / C_CAPACITY;
    end loop;
    return result;
  end function build_percent_table;

  constant C_PERCENT : t_percent_table := build_percent_table;

  signal percent : natural range 0 to 100;
begin

  percent <= C_PERCENT(to_integer(total_count)) when total_count <= C_CAPACITY else 100;

  -- Gereksinimlerdeki eşikler: %0-49, %50-79, %80-99, %100
  occupancy_level <= C_LEVEL_FULL   when percent = 100 else
                     C_LEVEL_HIGH   when percent >= 80 else
                     C_LEVEL_MEDIUM when percent >= 50 else
                     C_LEVEL_LOW;

  occupancy_percent <= to_unsigned(percent, occupancy_percent'length);
  garage_full       <= '1' when total_count >= C_CAPACITY else '0';

end architecture rtl;
