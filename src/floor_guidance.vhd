-- Girişteki ve katlardaki göstergeler için değerler (ek özellik P4, gereksinimlerde istenmez;
-- parkcore_system içinde kullanılır).
--
-- parkcore_top'un doğrudan register'lardan gelen sayılarını, saklanan atamasını ve hata
-- bayraklarını, senkronize edilmiş acil durum girişini ve giriş kapısının kısa bir
-- kombinasyonel çıkışı olan entry_denied'ı okur. Çekirdeğin uzun kombinasyonel durum
-- çıkışları (yüzde, seviye, garage_full) kullanılmaz. Aynı clock'taki gösterge değerleri
-- birbirine aittir: üç clock önceki sayıları gösterirler. Öneri, çekirdeğin bir clock
-- gerisindedir.
--   aşama 1  sayıların kopyası
--   aşama 2  üçer katın toplamları, yüzdeler, sınırlar
--   aşama 3  transit, lambalar, geçerlilik
-- Sayılar bütünlüğünü kaybetmişse data_valid 0'dır, bütün lambalar söner ve boş yer
-- gösterilmez. boş = kapasite - kattaki araçlar; tek tek park yerleri hakkında hiçbir
-- şey bilinmez.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.parkcore_pkg.all;

entity floor_guidance is
  generic (
    G_FLOORS         : t_floors         := 3;
    G_FLOOR_CAPACITY : t_floor_capacity := 10
  );
  port (
    clk             : in  std_logic;
    rst             : in  std_logic;
    -- parkcore_top'tan gelenler
    total_count     : in  unsigned(total_count_width(G_FLOORS, G_FLOOR_CAPACITY) - 1 downto 0);
    floor_counts    : in  unsigned(G_FLOORS * floor_count_width(G_FLOOR_CAPACITY) - 1 downto 0);
    count_fault     : in  std_logic;   -- fault_flags(C_FAULT_COUNT_INTEGRITY): not count_valid, bir clock sonra
    assigned_floor  : in  unsigned(floor_index_width(G_FLOORS) - 1 downto 0);
    assigned_valid  : in  std_logic;
    entry_denied    : in  std_logic;
    emergency       : in  std_logic;   -- senkronize edilmiş
    -- Garaj
    data_valid      : out std_logic;
    disp_total      : out unsigned(total_count_width(G_FLOORS, G_FLOOR_CAPACITY) - 1 downto 0);
    disp_transit    : out unsigned(total_count_width(G_FLOORS, G_FLOOR_CAPACITY) - 1 downto 0);
    disp_percent    : out unsigned(C_PERCENT_W - 1 downto 0);
    disp_lamps      : out std_logic_vector(3 downto 0);   -- kırmızı, turuncu, sarı, yeşil
    -- Katlar, n. kat n indeksinde
    floor_occupied  : out unsigned(G_FLOORS * floor_count_width(G_FLOOR_CAPACITY) - 1 downto 0);
    floor_free      : out unsigned(G_FLOORS * floor_count_width(G_FLOOR_CAPACITY) - 1 downto 0);
    floor_percent   : out unsigned(C_PERCENT_W * G_FLOORS - 1 downto 0);
    floor_lamps     : out std_logic_vector(4 * G_FLOORS - 1 downto 0);
    floor_full      : out std_logic_vector(G_FLOORS - 1 downto 0);
    -- Çekirdeğin önerisi, yalnızca uygulanabildiği sürece
    recommend_floor : out unsigned(floor_index_width(G_FLOORS) - 1 downto 0);
    recommend_valid : out std_logic
  );
end entity floor_guidance;

architecture rtl of floor_guidance is
  constant C_FLOOR_W  : positive := floor_count_width(G_FLOOR_CAPACITY);
  constant C_TOTAL_W  : positive := total_count_width(G_FLOORS, G_FLOOR_CAPACITY);
  constant C_CAPACITY : positive := G_FLOORS * G_FLOOR_CAPACITY;
  constant C_GROUPS   : positive := (G_FLOORS + 2) / 3;
  constant C_SUM_W    : positive := bits_for_value(maximum(G_FLOORS * (2 ** C_FLOOR_W - 1), 2 ** C_TOTAL_W - 1));

  type t_percent_table is array (natural range <>) of natural range 0 to 100;
  type t_sums is array (0 to C_GROUPS - 1) of unsigned(C_SUM_W - 1 downto 0);

  function build_percent_table(capacity : positive) return t_percent_table is
    variable result : t_percent_table(0 to capacity);
  begin
    for count in result'range loop
      result(count) := (count * 100) / capacity;
    end loop;
    return result;
  end function build_percent_table;

  constant C_TOTAL_PERCENT : t_percent_table := build_percent_table(C_CAPACITY);
  constant C_FLOOR_PERCENT : t_percent_table := build_percent_table(G_FLOOR_CAPACITY);

  function lamp_pattern(percent : natural) return std_logic_vector is
  begin
    if percent >= 100 then
      return "1000";
    elsif percent >= 80 then
      return "0100";
    elsif percent >= 50 then
      return "0010";
    end if;
    return "0001";
  end function lamp_pattern;

  signal total_1, total_2 : unsigned(C_TOTAL_W - 1 downto 0) := (others => '0');
  signal floors_1         : unsigned(floor_counts'range) := (others => '0');
  signal sums_2           : t_sums := (others => (others => '0'));
  signal percent_2        : natural range 0 to 100 := 0;
  signal valid_2          : std_logic := '0';
  signal started          : std_logic := '0';    -- aşama 1, reset'ten sonra alınmış bir değer tutuyor
begin

  p_garage : process (clk)
    variable sum : unsigned(C_SUM_W - 1 downto 0);
  begin
    if rising_edge(clk) then
      if rst = '1' then
        started      <= '0';
        valid_2      <= '0';
        data_valid   <= '0';
        disp_total   <= (others => '0');
        disp_transit <= (others => '0');
        disp_percent <= (others => '0');
        disp_lamps   <= (others => '0');
      else
        started  <= '1';
        total_1  <= total_count;
        floors_1 <= floor_counts;

        for g in 0 to C_GROUPS - 1 loop
          sum := (others => '0');
          for n in 3 * g to minimum(3 * g + 2, G_FLOORS - 1) loop
            sum := sum + floors_1((n + 1) * C_FLOOR_W - 1 downto n * C_FLOOR_W);
          end loop;
          sums_2(g) <= sum;
        end loop;
        percent_2 <= 100;
        if total_1 <= C_CAPACITY then
          percent_2 <= C_TOTAL_PERCENT(to_integer(total_1));
        end if;
        total_2 <= total_1;
        valid_2 <= started and not count_fault;   -- aşama 1'deki sayılara aittir

        data_valid   <= valid_2;
        disp_total   <= total_2;
        disp_percent <= to_unsigned(percent_2, C_PERCENT_W);
        sum := resize(total_2, C_SUM_W);
        for g in 0 to C_GROUPS - 1 loop
          sum := sum - sums_2(g);                 -- valid_2 1 iken hiçbir zaman negatif değildir
        end loop;
        disp_transit <= (others => '0');
        disp_lamps   <= (others => '0');
        if valid_2 = '1' then
          disp_transit <= sum(C_TOTAL_W - 1 downto 0);
          disp_lamps   <= lamp_pattern(percent_2);
        end if;
      end if;
    end if;
  end process p_garage;

  g_floor : for n in 0 to G_FLOORS - 1 generate
    signal count_1, count_2 : unsigned(C_FLOOR_W - 1 downto 0);
    signal floor_percent_2  : natural range 0 to 100 := 0;
  begin
    count_1 <= floors_1((n + 1) * C_FLOOR_W - 1 downto n * C_FLOOR_W);

    p_floor : process (clk)
    begin
      if rising_edge(clk) then
        count_2         <= count_1;
        floor_percent_2 <= 100;
        if count_1 <= G_FLOOR_CAPACITY then
          floor_percent_2 <= C_FLOOR_PERCENT(to_integer(count_1));
        end if;

        floor_occupied((n + 1) * C_FLOOR_W - 1 downto n * C_FLOOR_W) <= count_2;
        floor_percent((n + 1) * C_PERCENT_W - 1 downto n * C_PERCENT_W) <= to_unsigned(floor_percent_2, C_PERCENT_W);
        floor_free((n + 1) * C_FLOOR_W - 1 downto n * C_FLOOR_W) <= (others => '0');
        floor_lamps(4 * n + 3 downto 4 * n) <= (others => '0');
        floor_full(n) <= '0';
        if valid_2 = '1' and rst = '0' then
          floor_lamps(4 * n + 3 downto 4 * n) <= lamp_pattern(floor_percent_2);
          if count_2 >= G_FLOOR_CAPACITY then
            floor_full(n) <= '1';
          else
            floor_free((n + 1) * C_FLOOR_W - 1 downto n * C_FLOOR_W) <= G_FLOOR_CAPACITY - count_2;
          end if;
        end if;
      end if;
    end process p_floor;
  end generate g_floor;

  p_recommend : process (clk)
  begin
    if rising_edge(clk) then
      recommend_floor <= assigned_floor;
      recommend_valid <= assigned_valid and not entry_denied and not count_fault
                         and not emergency and not rst;
    end if;
  end process p_recommend;

end architecture rtl;
