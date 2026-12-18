-- Register'lı çıkışlar, giriş ışığı ve gösterge değerleriyle ParkCore.
--
-- parkcore_top gereksinimlerin tamamını gerçekleştirir ve değiştirilmeden kullanılır. Bu modül şunları ekler:
--   1. çekirdeğin her çıkışına bir register. Bütün çıkışlar tam olarak bir clock sonra
--      görünür ve birbirleriyle hizalı kalır. Register ile port arasında lojik kalmaz; bu
--      yüzden bariyer komutlarında geçici darbe olmaz ve bütün çıkış yolları kısadır.
--      Register'lar çekirdeğin reset değerleriyle başlar ve reset'te bu değerleri alır: iki kol da açık.
--   2. entry_sign ve floor_guidance. Çekirdeği okurlar, çekirdeğe geri dönen bir yolları yoktur.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.parkcore_pkg.all;

entity parkcore_system is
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
    fault_flags        : out std_logic_vector(C_FAULT_W - 1 downto 0);
    -- Giriş ışığı (entry_sign)
    sign_green         : out std_logic;
    sign_red           : out std_logic;
    sign_fault         : out std_logic;
    -- Göstergeler (floor_guidance), çekirdeğin sayaçlarından üç clock sonra
    data_valid         : out std_logic;   -- 0: müsaitlik gösterme
    disp_total         : out unsigned(total_count_width(G_FLOORS, G_FLOOR_CAPACITY) - 1 downto 0);
    disp_transit       : out unsigned(total_count_width(G_FLOORS, G_FLOOR_CAPACITY) - 1 downto 0);
    disp_percent       : out unsigned(C_PERCENT_W - 1 downto 0);
    disp_lamps         : out std_logic_vector(3 downto 0);   -- kırmızı, turuncu, sarı, yeşil
    floor_occupied     : out unsigned(G_FLOORS * floor_count_width(G_FLOOR_CAPACITY) - 1 downto 0);
    floor_free         : out unsigned(G_FLOORS * floor_count_width(G_FLOOR_CAPACITY) - 1 downto 0);
    floor_percent      : out unsigned(C_PERCENT_W * G_FLOORS - 1 downto 0);
    floor_lamps        : out std_logic_vector(4 * G_FLOORS - 1 downto 0);
    floor_full         : out std_logic_vector(G_FLOORS - 1 downto 0);
    recommend_floor    : out unsigned(floor_index_width(G_FLOORS) - 1 downto 0);   -- 0 = 1. kat
    recommend_valid    : out std_logic
  );
end entity parkcore_system;

architecture rtl of parkcore_system is
  -- Çekirdeğin çıkışları
  signal core_entry_barrier_open : std_logic;
  signal core_exit_barrier_open  : std_logic;
  signal core_entry_denied       : std_logic;
  signal core_assigned_floor     : unsigned(floor_index_width(G_FLOORS) - 1 downto 0);
  signal core_assigned_valid     : std_logic;
  signal core_total_count        : unsigned(total_count_width(G_FLOORS, G_FLOOR_CAPACITY) - 1 downto 0);
  signal core_floor_counts       : unsigned(G_FLOORS * floor_count_width(G_FLOOR_CAPACITY) - 1 downto 0);
  signal core_transit_count      : unsigned(total_count_width(G_FLOORS, G_FLOOR_CAPACITY) - 1 downto 0);
  signal core_occupancy_percent  : unsigned(C_PERCENT_W - 1 downto 0);
  signal core_occupancy_level    : std_logic_vector(1 downto 0);
  signal core_garage_full        : std_logic;
  signal core_count_valid        : std_logic;
  signal core_alarm              : std_logic;
  signal core_fault_flags        : std_logic_vector(C_FAULT_W - 1 downto 0);

  -- Çıkış register'ları. Başlangıç değerleri reset değerlerine eşittir.
  signal reg_entry_barrier_open  : std_logic := '1';
  signal reg_exit_barrier_open   : std_logic := '1';
  signal reg_entry_denied        : std_logic := '0';
  signal reg_assigned_floor      : unsigned(floor_index_width(G_FLOORS) - 1 downto 0) := (others => '0');
  signal reg_assigned_valid      : std_logic := '0';
  signal reg_total_count         : unsigned(total_count_width(G_FLOORS, G_FLOOR_CAPACITY) - 1 downto 0) := (others => '0');
  signal reg_floor_counts        : unsigned(G_FLOORS * floor_count_width(G_FLOOR_CAPACITY) - 1 downto 0) := (others => '0');
  signal reg_transit_count       : unsigned(total_count_width(G_FLOORS, G_FLOOR_CAPACITY) - 1 downto 0) := (others => '0');
  signal reg_occupancy_percent   : unsigned(C_PERCENT_W - 1 downto 0) := (others => '0');
  signal reg_occupancy_level     : std_logic_vector(1 downto 0) := (others => '0');
  signal reg_garage_full         : std_logic := '0';
  signal reg_count_valid         : std_logic := '1';
  signal reg_alarm               : std_logic := '0';
  signal reg_fault_flags         : std_logic_vector(C_FAULT_W - 1 downto 0) := (others => '0');

  -- Işık için koşullandırılmış girişler; çekirdek kendi girişlerini dışarı vermez
  signal tick        : std_logic;
  signal sensor_a    : std_logic;
  signal sensor_b    : std_logic;
  signal emergency_s : std_logic;
  signal alarm_ack_s : std_logic;
begin

  core : entity work.parkcore_top
    generic map (
      G_FLOORS => G_FLOORS,
      G_FLOOR_CAPACITY => G_FLOOR_CAPACITY,
      G_CLK_HZ => G_CLK_HZ,
      G_FILTER_MS => G_FILTER_MS,
      G_HOLD_OPEN_MS => G_HOLD_OPEN_MS,
      G_CLOSE_TRAVEL_MS => G_CLOSE_TRAVEL_MS,
      G_PASSAGE_TIMEOUT_MS => G_PASSAGE_TIMEOUT_MS,
      G_RESERVATION_EN => G_RESERVATION_EN)
    port map (
      clk => clk,
      rst => rst,
      entry_sensor_a => entry_sensor_a,
      entry_sensor_b => entry_sensor_b,
      exit_sensor_a => exit_sensor_a,
      exit_sensor_b => exit_sensor_b,
      floor_sensor_a => floor_sensor_a,
      floor_sensor_b => floor_sensor_b,
      emergency => emergency,
      alarm_ack => alarm_ack,
      entry_barrier_open => core_entry_barrier_open,
      exit_barrier_open => core_exit_barrier_open,
      entry_denied => core_entry_denied,
      assigned_floor => core_assigned_floor,
      assigned_valid => core_assigned_valid,
      total_count => core_total_count,
      floor_counts => core_floor_counts,
      transit_count => core_transit_count,
      occupancy_percent => core_occupancy_percent,
      occupancy_level => core_occupancy_level,
      garage_full => core_garage_full,
      count_valid => core_count_valid,
      alarm => core_alarm,
      fault_flags => core_fault_flags);

  p_outputs : process (clk)
  begin
    if rising_edge(clk) then
      if rst = '1' then
        reg_entry_barrier_open  <= '1';
        reg_exit_barrier_open   <= '1';
        reg_entry_denied        <= '0';
        reg_assigned_floor      <= (others => '0');
        reg_assigned_valid      <= '0';
        reg_total_count         <= (others => '0');
        reg_floor_counts        <= (others => '0');
        reg_transit_count       <= (others => '0');
        reg_occupancy_percent   <= (others => '0');
        reg_occupancy_level     <= (others => '0');
        reg_garage_full         <= '0';
        reg_count_valid         <= '1';
        reg_alarm               <= '0';
        reg_fault_flags         <= (others => '0');
      else
        reg_entry_barrier_open  <= core_entry_barrier_open;
        reg_exit_barrier_open   <= core_exit_barrier_open;
        reg_entry_denied        <= core_entry_denied;
        reg_assigned_floor      <= core_assigned_floor;
        reg_assigned_valid      <= core_assigned_valid;
        reg_total_count         <= core_total_count;
        reg_floor_counts        <= core_floor_counts;
        reg_transit_count       <= core_transit_count;
        reg_occupancy_percent   <= core_occupancy_percent;
        reg_occupancy_level     <= core_occupancy_level;
        reg_garage_full         <= core_garage_full;
        reg_count_valid         <= core_count_valid;
        reg_alarm               <= core_alarm;
        reg_fault_flags         <= core_fault_flags;
      end if;
    end if;
  end process p_outputs;

  entry_barrier_open <= reg_entry_barrier_open;
  exit_barrier_open  <= reg_exit_barrier_open;
  entry_denied       <= reg_entry_denied;
  assigned_floor     <= reg_assigned_floor;
  assigned_valid     <= reg_assigned_valid;
  total_count        <= reg_total_count;
  floor_counts       <= reg_floor_counts;
  transit_count      <= reg_transit_count;
  occupancy_percent  <= reg_occupancy_percent;
  occupancy_level    <= reg_occupancy_level;
  garage_full        <= reg_garage_full;
  count_valid        <= reg_count_valid;
  alarm              <= reg_alarm;
  fault_flags        <= reg_fault_flags;

  ticks : entity work.tick_generator
    generic map (G_CLK_HZ => G_CLK_HZ)
    port map (clk => clk, rst => rst, tick => tick);

  -- Çekirdektekiyle aynı filtre ve aynı tick
  sensor_inputs : entity work.input_conditioner
    generic map (G_WIDTH => 2, G_FILTER_MS => G_FILTER_MS, G_RESET_VALUE => '1')
    port map (clk => clk, rst => rst, tick => tick,
              async_in(1) => entry_sensor_a, async_in(0) => entry_sensor_b,
              sync_out(1) => sensor_a, sync_out(0) => sensor_b);

  level_inputs : entity work.input_conditioner
    generic map (G_WIDTH => 2, G_FILTER_MS => 0, G_RESET_VALUE => '0')
    port map (clk => clk, rst => rst, tick => tick,
              async_in(1) => emergency, async_in(0) => alarm_ack,
              sync_out(1) => emergency_s, sync_out(0) => alarm_ack_s);

  -- Çekirdeği çıkış register'larının önünden okur; böylece ışık ve bariyer komutu bu
  -- modülden aynı clock'ta çıkar.
  sign : entity work.entry_sign
    generic map (G_PASSAGE_TIMEOUT_MS => G_PASSAGE_TIMEOUT_MS)
    port map (
      clk => clk, rst => rst, tick => tick, sensor_a => sensor_a, sensor_b => sensor_b,
      emergency => emergency_s, alarm_ack => alarm_ack_s,
      barrier_open => core_entry_barrier_open, denied => core_entry_denied,
      garage_full => core_garage_full, count_fault => core_fault_flags(C_FAULT_COUNT_INTEGRITY),
      sign_green => sign_green, sign_red => sign_red, sign_fault => sign_fault);

  guidance : entity work.floor_guidance
    generic map (G_FLOORS => G_FLOORS, G_FLOOR_CAPACITY => G_FLOOR_CAPACITY)
    port map (
      clk => clk, rst => rst,
      total_count => core_total_count, floor_counts => core_floor_counts,
      count_fault => core_fault_flags(C_FAULT_COUNT_INTEGRITY),
      assigned_floor => core_assigned_floor, assigned_valid => core_assigned_valid,
      entry_denied => core_entry_denied, emergency => emergency_s,
      data_valid => data_valid, disp_total => disp_total, disp_transit => disp_transit,
      disp_percent => disp_percent, disp_lamps => disp_lamps,
      floor_occupied => floor_occupied, floor_free => floor_free, floor_percent => floor_percent,
      floor_lamps => floor_lamps, floor_full => floor_full,
      recommend_floor => recommend_floor, recommend_valid => recommend_valid);

end architecture rtl;
