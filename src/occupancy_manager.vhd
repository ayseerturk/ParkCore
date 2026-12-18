-- Toplam sayacın ve kat sayaçlarının tek sahibi.
--
-- Bir clock'taki bütün olaylar aynı kenarda uygulanır. Her sayaçta önce çıkan araçlar
-- çıkarılır, sonra girenler eklenir: çıkan bir araç daha önce içeride olmuş
-- olmalıdır.
-- Nominal kapasite hiçbir sayacı sınırlamaz. Gösterilemeyen bir olay sayacı sınırında
-- bırakır ve count_valid'i reset'e kadar 0 yapar.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.parkcore_pkg.all;

entity occupancy_manager is
  generic (
    G_FLOORS         : t_floors         := 3;
    G_FLOOR_CAPACITY : t_floor_capacity := 10
  );
  port (
    clk           : in  std_logic;
    rst           : in  std_logic;
    -- Tamamlanmış geçişler, her biri bir clock
    entry_pass_ab : in  std_logic;   -- araç içeri girdi
    entry_pass_ba : in  std_logic;   -- araç girişten çıktı (ters yön)
    exit_pass_ab  : in  std_logic;   -- araç çıktı
    exit_pass_ba  : in  std_logic;   -- araç çıkıştan girdi (ters yön)
    floor_pass_ab : in  std_logic_vector(G_FLOORS - 1 downto 0);   -- kata çıkış
    floor_pass_ba : in  std_logic_vector(G_FLOORS - 1 downto 0);   -- kattan ayrılış
    total_count   : out unsigned(total_count_width(G_FLOORS, G_FLOOR_CAPACITY) - 1 downto 0);
    floor_counts  : out unsigned(G_FLOORS * floor_count_width(G_FLOOR_CAPACITY) - 1 downto 0);
    transit_count : out unsigned(total_count_width(G_FLOORS, G_FLOOR_CAPACITY) - 1 downto 0);
    count_valid   : out std_logic;   -- 0: sayılar reset'e kadar yalnızca tahmindir
    over_capacity : out std_logic;   -- toplam ya da bir kat nominal kapasitenin üstünde
    transit_error : out std_logic    -- katlarda garajdakinden fazla araç var
  );
end entity occupancy_manager;

architecture rtl of occupancy_manager is
  constant C_TOTAL_W   : positive := total_count_width(G_FLOORS, G_FLOOR_CAPACITY);
  constant C_FLOOR_W   : positive := floor_count_width(G_FLOOR_CAPACITY);
  constant C_CAPACITY  : positive := G_FLOORS * G_FLOOR_CAPACITY;
  constant C_TOTAL_MAX : positive := 2 ** C_TOTAL_W - 1;
  constant C_FLOOR_MAX : positive := 2 ** C_FLOOR_W - 1;
  constant C_GROUPS    : positive := (G_FLOORS + 2) / 3;   -- katlar üçlü gruplar hâlinde
  constant C_SUM_W     : positive := bits_for_value(maximum(G_FLOORS * C_FLOOR_MAX, C_TOTAL_MAX));

  type t_floor_array is array (0 to G_FLOORS - 1) of natural range 0 to C_FLOOR_MAX;

  signal total  : natural range 0 to C_TOTAL_MAX := 0;
  signal floors : t_floor_array := (others => 0);
  signal intact : std_logic := '1';   -- ilk bütünlük kaybında 0 olur
  signal floors_above_total : std_logic;          -- kat toplamı genel toplamın üstünde
begin

  p_count : process (clk)
    variable next_total : natural range 0 to C_TOTAL_MAX;
    variable next_floor : natural range 0 to C_FLOOR_MAX;
    variable lost       : std_logic;     -- bir olay gösterilemedi

    function to_count(event : std_logic) return natural is
    begin
      if event = '1' then
        return 1;
      end if;
      return 0;
    end function to_count;

    -- Bir clock'taki çıkan ve giren araçları bir sayaca tek adımda uygular (tek toplayıcı).
    -- İçeride olandan fazla araç çıkarsa sayaç 0'dan yeniden başlar ve yalnızca giren araçlar
    -- sayılır; sonuç maximum_value'nun üstündeyse sayaç maximum_value'da kalır. Her iki
    -- durumda da failed 1 yapılır.
    procedure update_count(variable value : inout natural;
                    leaving, entering : in natural range 0 to 2;
                    maximum_value : in natural; variable failed : inout std_logic) is
      variable result : integer range -2 to maximum_value + 2;
    begin
      result := value + (entering - leaving);
      if leaving > value then           -- içeride olandan fazla araç çıktı
        value  := entering;
        failed := '1';
      elsif result > maximum_value then
        value  := maximum_value;
        failed := '1';
      else
        value := result;
      end if;
    end procedure update_count;
  begin
    if rising_edge(clk) then
      if rst = '1' then
        total  <= 0;
        floors <= (others => 0);
        intact <= '1';
      else
        lost := '0';

        next_total := total;
        update_count(next_total,
              leaving  => to_count(exit_pass_ab) + to_count(entry_pass_ba),
              entering => to_count(entry_pass_ab) + to_count(exit_pass_ba),
              maximum_value => C_TOTAL_MAX, failed => lost);
        total <= next_total;

        for n in 0 to G_FLOORS - 1 loop
          next_floor := floors(n);
          update_count(next_floor,
                leaving  => to_count(floor_pass_ba(n)),
                entering => to_count(floor_pass_ab(n)),
                maximum_value => C_FLOOR_MAX, failed => lost);
          floors(n) <= next_floor;
        end loop;

        if lost = '1' or floors_above_total = '1' then
          intact <= '0';
        end if;
      end if;
    end if;
  end process p_count;

  -- transit = toplam - katların toplamı. Farkın işareti katlarda garajdakinden fazla araç
  -- olup olmadığını söyler; bu yüzden ayrı bir karşılaştırma gerekmez.
  -- Katlar üçlü gruplar hâlinde, gruplar da iki yarı hâlinde toplanır; böylece çok kat
  -- olduğunda toplama zinciri kısa kalır.
  p_transit : process (all)
    type t_sums is array (natural range <>) of unsigned(C_SUM_W - 1 downto 0);
    variable group_sum  : t_sums(0 to C_GROUPS - 1);
    variable half_sum   : t_sums(0 to 1);
    variable difference : signed(C_SUM_W downto 0);
  begin
    group_sum := (others => (others => '0'));
    for n in 0 to G_FLOORS - 1 loop
      group_sum(n / 3) := group_sum(n / 3) + floors(n);
    end loop;
    half_sum := (others => (others => '0'));
    for g in 0 to C_GROUPS - 1 loop
      half_sum(g mod 2) := half_sum(g mod 2) + group_sum(g);
    end loop;
    difference := to_signed(total, C_SUM_W + 1) - signed('0' & half_sum(0))
                                                - signed('0' & half_sum(1));

    floors_above_total <= difference(difference'high);
    if difference(difference'high) = '1' then
      transit_count <= (others => '0');
    else
      transit_count <= unsigned(difference(C_TOTAL_W - 1 downto 0));
    end if;
  end process p_transit;

  p_over : process (all)
  begin
    over_capacity <= '0';
    if total > C_CAPACITY then
      over_capacity <= '1';
    end if;
    for n in 0 to G_FLOORS - 1 loop
      if floors(n) > G_FLOOR_CAPACITY then
        over_capacity <= '1';
      end if;
    end loop;
  end process p_over;

  g_floor_out : for n in 0 to G_FLOORS - 1 generate
    floor_counts((n + 1) * C_FLOOR_W - 1 downto n * C_FLOOR_W) <= to_unsigned(floors(n), C_FLOOR_W);
  end generate g_floor_out;

  total_count   <= to_unsigned(total, C_TOTAL_W);
  transit_error <= floors_above_total;
  count_valid   <= intact and not floors_above_total;

end architecture rtl;
