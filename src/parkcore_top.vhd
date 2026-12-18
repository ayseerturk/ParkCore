-- ParkCore çekirdeği: projenin bütün gereksinimlerini gerçekleştirir. Modülleri birbirine
-- bağlar, kendine ait bir davranış eklemez. Tasarımın üst seviyesi parkcore_system'dir (D-043).
--
-- Sensör çiftleri ("bölgeler") tek bir vektörde numaralandırılır; böylece bütün geçiş
-- algılayıcıları eşittir: bölge 0 = giriş kapısı, bölge 1 = çıkış kapısı,
-- bölge 2 + n = n indeksli kat (indeks 0 = 1. kat).

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.parkcore_pkg.all;

entity parkcore_top is
  generic (
    G_FLOORS             : t_floors           := 3;
    G_FLOOR_CAPACITY     : t_floor_capacity   := 10;
    G_CLK_HZ             : t_clk_hz           := 100_000_000;   -- 1000'in katı olmalı
    G_FILTER_MS          : t_sensor_filter_ms := 20;
    G_HOLD_OPEN_MS       : t_gate_time_ms     := 2000;
    G_CLOSE_TRAVEL_MS    : t_gate_time_ms     := 3000;
    G_PASSAGE_TIMEOUT_MS : t_passage_time_ms  := 30_000;
    G_RESERVATION_EN     : boolean            := false   -- true: bkz. floor_allocator (D-034)
  );
  port (
    clk                : in  std_logic;
    rst                : in  std_logic;   -- senkron, aktif yüksek
    -- Ham sensörler, 1 = araç var
    entry_sensor_a     : in  std_logic;   -- dış taraf
    entry_sensor_b     : in  std_logic;   -- iç taraf
    exit_sensor_a      : in  std_logic;   -- iç taraf
    exit_sensor_b      : in  std_logic;   -- dış taraf
    floor_sensor_a     : in  std_logic_vector(G_FLOORS - 1 downto 0);   -- rampa tarafı
    floor_sensor_b     : in  std_logic_vector(G_FLOORS - 1 downto 0);   -- kat tarafı
    emergency          : in  std_logic;
    alarm_ack          : in  std_logic;
    -- Kapılar
    entry_barrier_open : out std_logic;
    exit_barrier_open  : out std_logic;
    entry_denied       : out std_logic;
    assigned_floor     : out unsigned(floor_index_width(G_FLOORS) - 1 downto 0);   -- 0 = 1. kat
    assigned_valid     : out std_logic;
    -- Doluluk
    total_count        : out unsigned(total_count_width(G_FLOORS, G_FLOOR_CAPACITY) - 1 downto 0);
    floor_counts       : out unsigned(G_FLOORS * floor_count_width(G_FLOOR_CAPACITY) - 1 downto 0);
    transit_count      : out unsigned(total_count_width(G_FLOORS, G_FLOOR_CAPACITY) - 1 downto 0);
    occupancy_percent  : out unsigned(C_PERCENT_W - 1 downto 0);
    occupancy_level    : out std_logic_vector(1 downto 0);
    garage_full        : out std_logic;
    count_valid        : out std_logic;
    -- Hatalar
    alarm              : out std_logic;
    fault_flags        : out std_logic_vector(C_FAULT_W - 1 downto 0)
  );
end entity parkcore_top;

architecture rtl of parkcore_top is
  constant C_ZONES       : positive := G_FLOORS + 2;
  constant C_ENTRY       : natural  := 0;
  constant C_EXIT        : natural  := 1;
  constant C_FIRST_FLOOR : natural  := 2;

  signal tick : std_logic;

  -- Koşullandırılmış girişler
  signal sensors_raw   : std_logic_vector(2 * C_ZONES - 1 downto 0);   -- B yarısı & A yarısı
  signal sensors_clean : std_logic_vector(2 * C_ZONES - 1 downto 0);
  signal zone_a        : std_logic_vector(C_ZONES - 1 downto 0);
  signal zone_b        : std_logic_vector(C_ZONES - 1 downto 0);
  signal emergency_s   : std_logic;
  signal alarm_ack_s   : std_logic;

  -- Geçiş olayları ve sensör hataları, her bölge için bir bit
  signal pass_ab      : std_logic_vector(C_ZONES - 1 downto 0);
  signal pass_ba      : std_logic_vector(C_ZONES - 1 downto 0);
  signal seq_fault    : std_logic_vector(C_ZONES - 1 downto 0);
  signal timeout      : std_logic_vector(C_ZONES - 1 downto 0);
  signal supervise_en : std_logic_vector(C_ZONES - 1 downto 0);

  -- Doluluk ve kabul
  signal transit         : unsigned(transit_count'range);
  signal total           : unsigned(total_count'range);
  signal floors          : unsigned(floor_counts'range);
  signal count_ok        : std_logic;
  signal over_capacity   : std_logic;
  signal transit_error   : std_logic;
  signal full            : std_logic;
  signal floor_available : std_logic;
  signal has_space       : std_logic;
  signal admit           : std_logic;
  signal entry_clear     : std_logic;
  signal ramps_empty     : std_logic;
begin

  ticks : entity work.tick_generator
    generic map (G_CLK_HZ => G_CLK_HZ)
    port map (clk => clk, rst => rst, tick => tick);

  sensors_raw <= floor_sensor_b & exit_sensor_b & entry_sensor_b
                 & floor_sensor_a & exit_sensor_a & entry_sensor_a;
  zone_a      <= sensors_clean(C_ZONES - 1 downto 0);
  zone_b      <= sensors_clean(2 * C_ZONES - 1 downto C_ZONES);

  sensor_inputs : entity work.input_conditioner
    generic map (G_WIDTH => 2 * C_ZONES, G_FILTER_MS => G_FILTER_MS, G_RESET_VALUE => '1')
    port map (clk => clk, rst => rst, tick => tick,
              async_in => sensors_raw, sync_out => sensors_clean);

  -- Filtrelenmez; böylece acil durum birkaç clock içinde etki eder
  level_inputs : entity work.input_conditioner
    generic map (G_WIDTH => 2, G_FILTER_MS => 0, G_RESET_VALUE => '0')
    port map (clk => clk, rst => rst, tick => tick,
              async_in(1) => emergency, async_in(0) => alarm_ack,
              sync_out(1) => emergency_s, sync_out(0) => alarm_ack_s);

  g_zone : for z in 0 to C_ZONES - 1 generate
    passage : entity work.passage_fsm
      generic map (G_TIMEOUT_MS => G_PASSAGE_TIMEOUT_MS)
      port map (
        clk => clk, rst => rst, tick => tick,
        sensor_a => zone_a(z), sensor_b => zone_b(z), supervise_en => supervise_en(z),
        pass_ab => pass_ab(z), pass_ba => pass_ba(z),
        seq_fault => seq_fault(z), timeout => timeout(z));
  end generate g_zone;

  supervise_en(C_ZONES - 1 downto C_EXIT) <= (others => '1');   -- bölge 0: kararı giriş kapısı verir

  entry_gate : entity work.entry_gate_fsm
    generic map (G_HOLD_OPEN_MS => G_HOLD_OPEN_MS, G_CLOSE_TRAVEL_MS => G_CLOSE_TRAVEL_MS)
    port map (
      clk => clk, rst => rst, tick => tick,
      sensor_a => zone_a(C_ENTRY), sensor_b => zone_b(C_ENTRY),
      emergency => emergency_s, has_space => has_space,
      entry_barrier_open => entry_barrier_open, entry_denied => entry_denied,
      admit => admit, supervise_en => supervise_en(C_ENTRY));

  exit_gate : entity work.exit_gate_fsm
    generic map (G_HOLD_OPEN_MS => G_HOLD_OPEN_MS, G_CLOSE_TRAVEL_MS => G_CLOSE_TRAVEL_MS)
    port map (
      clk => clk, rst => rst, tick => tick,
      sensor_a => zone_a(C_EXIT), sensor_b => zone_b(C_EXIT),
      emergency => emergency_s, exit_barrier_open => exit_barrier_open);

  occupancy : entity work.occupancy_manager
    generic map (G_FLOORS => G_FLOORS, G_FLOOR_CAPACITY => G_FLOOR_CAPACITY)
    port map (
      clk => clk, rst => rst,
      entry_pass_ab => pass_ab(C_ENTRY), entry_pass_ba => pass_ba(C_ENTRY),
      exit_pass_ab => pass_ab(C_EXIT), exit_pass_ba => pass_ba(C_EXIT),
      floor_pass_ab => pass_ab(C_ZONES - 1 downto C_FIRST_FLOOR),
      floor_pass_ba => pass_ba(C_ZONES - 1 downto C_FIRST_FLOOR),
      total_count => total, floor_counts => floors, transit_count => transit,
      count_valid => count_ok, over_capacity => over_capacity, transit_error => transit_error);

  status : entity work.occupancy_status
    generic map (G_FLOORS => G_FLOORS, G_FLOOR_CAPACITY => G_FLOOR_CAPACITY)
    port map (
      total_count => total, occupancy_percent => occupancy_percent,
      occupancy_level => occupancy_level, garage_full => full);

  allocator : entity work.floor_allocator
    generic map (G_FLOORS => G_FLOORS, G_FLOOR_CAPACITY => G_FLOOR_CAPACITY,
                 G_RESERVATION_EN => G_RESERVATION_EN)
    port map (
      clk => clk, rst => rst, admit => admit, floor_counts => floors,
      entry_clear => entry_clear, entry_passed => pass_ab(C_ENTRY),
      floor_passed => pass_ab(C_ZONES - 1 downto C_FIRST_FLOOR),
      ramps_empty => ramps_empty, has_space => has_space,
      floor_available => floor_available,
      assigned_floor => assigned_floor, assigned_valid => assigned_valid);

  has_space   <= floor_available and not full;
  entry_clear <= not zone_a(C_ENTRY) and not zone_b(C_ENTRY);
  ramps_empty <= '1' when transit = 0 else '0';

  faults : entity work.fault_manager
    generic map (G_FLOORS => G_FLOORS)
    port map (
      clk => clk, rst => rst, alarm_ack => alarm_ack_s,
      seq_fault => seq_fault, timeout => timeout,
      entry_pass_ba => pass_ba(C_ENTRY), exit_pass_ba => pass_ba(C_EXIT),
      count_valid => count_ok, over_capacity => over_capacity, transit_error => transit_error,
      alarm => alarm, fault_flags => fault_flags);

  total_count   <= total;
  floor_counts  <= floors;
  transit_count <= transit;
  garage_full   <= full;
  count_valid   <= count_ok;

end architecture rtl;
