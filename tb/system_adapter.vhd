-- Yalnızca test için. parkcore_system'i parkcore_top entity adının arkasına koyar; böylece
-- sistem testbench'leri hiç değiştirilmeden onun üzerinde çalışır. RTL "rtl" kütüphanesine,
-- bu dosya "work" kütüphanesine derlenir (scripts/run_regression.ps1 -System).

library rtl;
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
    occupancy_percent  : out unsigned(6 downto 0);
    occupancy_level    : out std_logic_vector(1 downto 0);
    garage_full        : out std_logic;
    count_valid        : out std_logic;
    -- Hatalar
    alarm              : out std_logic;
    fault_flags        : out std_logic_vector(C_FAULT_W - 1 downto 0)
  );
end entity parkcore_top;


architecture system of parkcore_top is
begin
  dut : entity rtl.parkcore_system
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
      entry_barrier_open => entry_barrier_open,
      exit_barrier_open => exit_barrier_open,
      entry_denied => entry_denied,
      assigned_floor => assigned_floor,
      assigned_valid => assigned_valid,
      total_count => total_count,
      floor_counts => floor_counts,
      transit_count => transit_count,
      occupancy_percent => occupancy_percent,
      occupancy_level => occupancy_level,
      garage_full => garage_full,
      count_valid => count_valid,
      alarm => alarm,
      fault_flags => fault_flags,
      sign_green => open, sign_red => open, sign_fault => open, data_valid => open, disp_total => open,
      disp_transit => open, disp_percent => open, disp_lamps => open, floor_occupied => open,
      floor_free => open, floor_percent => open, floor_lamps => open, floor_full => open,
      recommend_floor => open, recommend_valid => open);
end architecture system;
