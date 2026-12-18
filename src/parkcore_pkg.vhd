-- ParkCore'un ortak sabitleri, generic aralıkları ve genişlik fonksiyonları.
-- Tasarımdaki her genişlik sabit sayılardan değil, bu fonksiyonlardan türetilir.

library ieee;
use ieee.std_logic_1164.all;

package parkcore_pkg is

  -- Geçerli generic aralıkları. Aralık dışındaki bir değer elaborasyonu durdurur.
  subtype t_floors           is integer range 1 to 16;
  subtype t_floor_capacity   is integer range 1 to 255;
  subtype t_clk_hz           is integer range 1000 to 1_000_000_000;
  subtype t_filter_ms        is integer range 0 to 1000;     -- 0: yalnızca synchronizer
  subtype t_sensor_filter_ms is integer range 1 to 1000;     -- sensörler her zaman filtrelenir
  subtype t_gate_time_ms     is integer range 1 to 60_000;
  subtype t_passage_time_ms  is integer range 1 to 600_000;

  -- Doluluk seviyeleri (M10)
  constant C_LEVEL_LOW    : std_logic_vector(1 downto 0) := "00";  -- %0-49
  constant C_LEVEL_MEDIUM : std_logic_vector(1 downto 0) := "01";  -- %50-79
  constant C_LEVEL_HIGH   : std_logic_vector(1 downto 0) := "10";  -- %80-99
  constant C_LEVEL_FULL   : std_logic_vector(1 downto 0) := "11";  -- %100

  -- Bir doluluk yüzdesinin genişliği (0-100)
  constant C_PERCENT_W : positive := 7;

  -- fault_flags içindeki bit konumları
  constant C_FAULT_SEQUENCE        : natural := 0;
  constant C_FAULT_TIMEOUT         : natural := 1;
  constant C_FAULT_COUNT_INTEGRITY : natural := 2;
  constant C_FAULT_OVER_CAPACITY   : natural := 3;
  constant C_FAULT_WRONG_WAY       : natural := 4;
  constant C_FAULT_TRANSIT         : natural := 5;
  constant C_FAULT_W               : positive := 6;

  -- 0 ile max_value arasındaki değerleri saklamak için gereken bit sayısı (en az 1).
  function bits_for_value(max_value : natural) return positive;

  -- Sayaç genişlikleri bir bit fazladır; böylece nominal kapasitenin üstündeki
  -- doluluk da tam olarak sayılır.
  function total_count_width(floors : t_floors; capacity : t_floor_capacity) return positive;
  function floor_count_width(capacity : t_floor_capacity) return positive;

  -- Sıfırdan başlayan bir kat indeksinin genişliği.
  function floor_index_width(floors : t_floors) return positive;

end package parkcore_pkg;

package body parkcore_pkg is

  function bits_for_value(max_value : natural) return positive is
    variable remaining : natural  := max_value / 2;
    variable bits      : positive := 1;
  begin
    while remaining > 0 loop
      remaining := remaining / 2;
      bits      := bits + 1;
    end loop;
    return bits;
  end function bits_for_value;

  function total_count_width(floors : t_floors; capacity : t_floor_capacity) return positive is
  begin
    return bits_for_value(floors * capacity) + 1;
  end function total_count_width;

  function floor_count_width(capacity : t_floor_capacity) return positive is
  begin
    return bits_for_value(capacity) + 1;
  end function floor_count_width;

  function floor_index_width(floors : t_floors) return positive is
  begin
    return bits_for_value(floors - 1);
  end function floor_index_width;

end package body parkcore_pkg;
