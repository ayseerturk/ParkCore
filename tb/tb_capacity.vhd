-- IT-20: dolu garaj, son boş yer ve retin önceliği, süren geçiş, sensör hatası,
-- reset ve acil durum (F-02, D-031). Elle yazılmış sonuçlar.
-- 5 kat x 20 araç: bir araç tam %1'dir; böylece dört seviyenin her sınırına tam
-- olarak ulaşılır. floor_allocator'ın iki modunda da çalışır.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library std;
use std.env.all;

use work.parkcore_pkg.all;
use work.tb_support_pkg.all;

entity tb_capacity is
  generic (
    G_RESERVATION : boolean := false;
    G_FORCE_FAIL  : boolean := false
  );
end entity tb_capacity;

architecture sim of tb_capacity is
  constant C_PERIOD  : time     := 1 ms;
  constant C_STEP    : time     := 10 ms;
  constant C_FLOOR_W : positive := floor_count_width(20);
  constant C_ENTRY   : natural  := 0;
  constant C_EXIT    : natural  := 1;
  constant C_OVER    : std_logic_vector(5 downto 0) := "001000";
  constant C_WRONG_WAY_OVER : std_logic_vector(5 downto 0) := "011000";

  type t_phase is (PH_START, PH_LEVELS, PH_REFUSED, PH_LAST_PLACE, PH_SAME_CLOCK, PH_AUTHORIZED,
                   PH_FAULT, PH_EMERGENCY, PH_UNAUTHORIZED, PH_RESET);
  signal phase : t_phase := PH_START;

  signal clk : std_logic := '0';
  signal rst : std_logic := '1';
  signal sensor_a, sensor_b   : std_logic_vector(6 downto 0) := (others => '0');
  signal emergency, alarm_ack : std_logic := '0';
  signal entry_open, exit_open, denied, assigned_valid, full, count_valid, alarm : std_logic;
  signal assigned       : unsigned(floor_index_width(5) - 1 downto 0);
  signal total, transit : unsigned(total_count_width(5, 20) - 1 downto 0);
  signal floors         : unsigned(5 * C_FLOOR_W - 1 downto 0);
  signal percent        : unsigned(6 downto 0);
  signal level          : std_logic_vector(1 downto 0);
  signal flags          : std_logic_vector(5 downto 0);
  signal total_changes  : natural := 0;
begin
  clk <= not clk after C_PERIOD / 2;
  total_changes <= total_changes + 1 when total'event;

  dut : entity work.parkcore_top
    generic map (G_FLOORS => 5, G_FLOOR_CAPACITY => 20, G_CLK_HZ => 1000, G_FILTER_MS => 3,
                 G_HOLD_OPEN_MS => 30, G_CLOSE_TRAVEL_MS => 20, G_PASSAGE_TIMEOUT_MS => 400,
                 G_RESERVATION_EN => G_RESERVATION)
    port map (
      clk => clk, rst => rst,
      entry_sensor_a => sensor_a(0), entry_sensor_b => sensor_b(0),
      exit_sensor_a => sensor_a(1), exit_sensor_b => sensor_b(1),
      floor_sensor_a => sensor_a(6 downto 2), floor_sensor_b => sensor_b(6 downto 2),
      emergency => emergency, alarm_ack => alarm_ack,
      entry_barrier_open => entry_open, exit_barrier_open => exit_open, entry_denied => denied,
      assigned_floor => assigned, assigned_valid => assigned_valid,
      total_count => total, floor_counts => floors, transit_count => transit,
      occupancy_percent => percent, occupancy_level => level, garage_full => full,
      count_valid => count_valid, alarm => alarm, fault_flags => flags);

  p_main : process
    variable checks  : natural := 0;
    variable changes : natural;

    procedure sensors(zone : natural; value : std_logic_vector(1 downto 0); steps : positive := 1) is
    begin
      sensor_a(zone) <= value(1);
      sensor_b(zone) <= value(0);
      wait for steps * C_STEP;
    end procedure sensors;

    procedure forward(zone : natural) is
    begin
      sensors(zone, "10");  sensors(zone, "11");  sensors(zone, "01");  sensors(zone, "00");
    end procedure forward;

    procedure backward(zone : natural) is
    begin
      sensors(zone, "01");  sensors(zone, "11");  sensors(zone, "10");  sensors(zone, "00");
    end procedure backward;

    procedure drive_on is                          -- giriş A sensöründeki araç içeri girer
    begin
      sensors(C_ENTRY, "11");  sensors(C_ENTRY, "01");  sensors(C_ENTRY, "00");
    end procedure drive_on;

    procedure leave_from(floor : positive) is
    begin
      backward(floor + 1);
      forward(C_EXIT);
    end procedure leave_from;

    procedure acknowledge is
    begin
      alarm_ack <= '1';  wait for C_STEP;
      alarm_ack <= '0';  wait for C_STEP;
    end procedure acknowledge;

    procedure expect(vehicles : natural; fault : std_logic_vector(5 downto 0); message : string) is
      variable sum : natural := 0;
    begin
      for n in 0 to 4 loop
        sum := sum + to_integer(floors((n + 1) * C_FLOOR_W - 1 downto n * C_FLOOR_W));
      end loop;
      check(checks, total = vehicles, "IT-20", message & ": total " & integer'image(to_integer(total)));
      check(checks, transit = vehicles - sum, "IT-20", message & ": total = floors + ramps");
      check(checks, flags = fault, "IT-20", message & ": flags " & to_string(flags));
      check(checks, (full = '1') = (vehicles >= 100), "IT-20", message & ": full");
      check(checks, count_valid = '1', "IT-20", message & ": counts valid");
    end procedure expect;

    procedure expect_refused(message : string) is
    begin
      check(checks, entry_open = '0' and denied = '1', "IT-20", message & ": arm down, refused");
    end procedure expect_refused;

    procedure start_phase(value : t_phase) is
    begin
      phase <= value;
      report "EVIDENCE " & t_phase'image(value) & " starts at " & time'image(now);
    end procedure start_phase;

    function expected_level(n : natural) return std_logic_vector is
    begin
      if n <= 49 then return "00"; elsif n <= 79 then return "01"; elsif n <= 99 then return "10"; end if;
      return "11";
    end function expected_level;
  begin
    wait for 130 us;
    wait for C_STEP;
    rst <= '0';
    wait for 8 * C_STEP;

    -------------------------------------------------- seviyeler %0-49, %50-79, %80-99, %100
    start_phase(PH_LEVELS);
    check(checks, percent = 0 and level = "00", "IT-20", "empty");
    for n in 1 to 100 loop
      sensors(C_ENTRY, "10");
      check(checks, entry_open = '1' and denied = '0' and assigned = (n - 1) mod 5, "IT-20",
            "vehicle " & integer'image(n) & " admitted to the emptiest floor");
      drive_on;
      forward((n - 1) mod 5 + 2);
      check(checks, total = n and percent = n and level = expected_level(n), "IT-20",
            "level at " & integer'image(n) & " %");
    end loop;
    for n in 99 downto 78 loop                     -- ve tekrar aşağı
      leave_from((99 - n) mod 5 + 1);
      check(checks, percent = n and level = expected_level(n), "IT-20", "falling, " & integer'image(n) & " %");
    end loop;
    for n in 79 to 100 loop
      sensors(C_ENTRY, "10");  drive_on;  forward(to_integer(assigned) + 2);
    end loop;
    expect(100, "000000", "full");

    -------------------------------------------------- dolu: yeni bir istek reddedilir
    start_phase(PH_REFUSED);
    wait for 10 * C_STEP;
    for i in 1 to 5 loop
      sensors(C_ENTRY, "10", 10);
      expect_refused("request " & integer'image(i));
      sensors(C_ENTRY, "00", 2);
      check(checks, denied = '0' and entry_open = '0', "IT-20", "vehicle gives up");
    end loop;
    sensors(C_ENTRY, "10", 2);
    backward(2);
    expect_refused("a vehicle on the ramp still counts");
    forward(2);
    expect(100, "000000", "nobody was counted");

    -------------------------------------------------- son boş yer
    start_phase(PH_LAST_PLACE);
    leave_from(4);                                 -- biri A'da bekler
    check(checks, entry_open = '1' and denied = '0' and assigned = 3, "IT-20", "waiting vehicle admitted to floor 4");
    check(checks, full = '0', "IT-20", "not full until the passage is complete");
    drive_on;
    expect(100, "000000", "took the last place");
    sensors(C_ENTRY, "10", 2);                     -- kol hâlâ yukarıda
    check(checks, denied = '1' and entry_open = '1', "IT-20", "next one refused by the sign");
    sensors(C_ENTRY, "00", 10);
    sensors(C_ENTRY, "10", 2);
    expect_refused("next one refused by the arm");
    sensors(C_ENTRY, "00", 2);
    forward(5);

    -------------------------------------------------- giriş ve çıkış aynı clock'ta tamamlanır
    start_phase(PH_SAME_CLOCK);
    leave_from(1);                                 -- 99
    backward(3);                                   -- biri çıkış rampasında
    sensors(C_ENTRY, "10");
    sensors(C_EXIT, "10");
    sensors(C_EXIT, "11");  sensors(C_ENTRY, "11");
    sensors(C_EXIT, "01");  sensors(C_ENTRY, "01");
    changes := total_changes;
    sensor_b(C_ENTRY) <= '0';
    sensor_b(C_EXIT)  <= '0';
    wait for C_STEP;
    check(checks, total_changes = changes, "IT-20", "last place taken and freed: total never moves");
    expect(99, "000000", "still one place");
    sensors(C_ENTRY, "10", 2);
    check(checks, entry_open = '1' and denied = '0', "IT-20", "and it is given to the next vehicle");
    drive_on;
    expect(100, "000000", "full again");
    wait for 10 * C_STEP;
    -- Dolu: araç ayrılır ve bekleyen kabul edilir; yeri yalnızca biri alır
    sensors(C_ENTRY, "10", 2);
    expect_refused("full with two on the ramps");
    forward(2);
    forward(3);
    leave_from(5);
    check(checks, denied = '0' and entry_open = '1', "IT-20", "admitted after the exit");
    drive_on;
    sensors(C_ENTRY, "10", 2);
    check(checks, denied = '1', "IT-20", "one place, one vehicle");
    sensors(C_ENTRY, "00", 10);
    forward(6);
    expect(100, "000000", "full");

    -------------------------------------------------- izin verilmiş geçiş tamamlanır
    start_phase(PH_AUTHORIZED);
    leave_from(2);
    sensors(C_ENTRY, "10");                        -- 99'da kabul edildi
    sensors(C_ENTRY, "11");                        -- kolun altında
    emergency <= '1';  wait for C_STEP;
    backward(C_EXIT);                              -- çıkıştan ters yönde girdi: şimdi dolu
    emergency <= '0';  wait for C_STEP;
    expect(100, "010000", "full while an admitted vehicle stands under the arm");
    for i in 1 to 20 loop
      wait for C_STEP;
      check(checks, entry_open = '1' and denied = '0', "IT-20", "passage goes on, arm stays up");
    end loop;
    sensors(C_ENTRY, "01");  sensors(C_ENTRY, "00");
    expect(101, C_WRONG_WAY_OVER, "counted and reported, not hidden");
    sensors(C_ENTRY, "10", 2);
    check(checks, denied = '1', "IT-20", "refused above capacity");
    sensors(C_ENTRY, "00", 10);
    forward(C_EXIT);
    acknowledge;
    expect(100, "000000", "back to 100");
    forward(3);

    -------------------------------------------------- sensör hatası ne kabul eder ne de kolu açar
    start_phase(PH_FAULT);
    sensors(C_ENTRY, "10", 2);
    sensors(3, "11");                              -- 2. katta imkânsız sıra
    expect_refused("fault on a floor");
    check(checks, flags = "000001" and alarm = '1', "IT-20", "alarm");
    sensors(3, "00", 2);
    acknowledge;
    sensors(C_ENTRY, "11", 2);                     -- reddedildi, ama B de bir araç bildiriyor
    expect(100, "000000", "not a fault: A then B");
    check(checks, entry_open = '0', "IT-20", "the arm does not open by a sensor pattern");
    sensors(C_ENTRY, "10", 2);
    expect_refused("again only at A");

    -------------------------------------------------- acil durum ret ve hataya göre önceliklidir
    start_phase(PH_EMERGENCY);
    sensors(3, "11");
    emergency <= '1';  wait for 5 * C_PERIOD;
    check(checks, entry_open = '1' and exit_open = '1' and denied = '0' and flags = "000001", "IT-20",
          "opens while full, refusing and in fault");
    sensors(3, "00", 2);
    acknowledge;
    drive_on;
    expect(101, C_OVER, "entry during the emergency is counted");
    sensors(C_ENTRY, "10");  sensors(C_ENTRY, "11");
    emergency <= '0';  wait for 10 * C_STEP;
    check(checks, entry_open = '1' and exit_open = '0', "IT-20", "released with a vehicle under the arm");
    sensors(C_ENTRY, "10");
    check(checks, denied = '1' and entry_open = '1', "IT-20", "refused, but the arm stays up for it");
    sensors(C_ENTRY, "00", 10);
    check(checks, entry_open = '0', "IT-20", "arm down when the zone is clear");
    forward(C_EXIT);
    acknowledge;
    expect(100, "000000", "back to 100");

    -------------------------------------------------- izinsiz fiziksel giriş
    start_phase(PH_UNAUTHORIZED);
    leave_from(3);
    forward(C_ENTRY);                              -- 100, kol hâlâ yukarıda
    sensors(C_ENTRY, "10", 2);
    check(checks, denied = '1' and entry_open = '1', "IT-20", "refused at the open arm");
    drive_on;                                      -- ışığa uymaz
    expect(101, C_OVER, "cannot be prevented, is counted and reported");
    forward(4);  forward(C_EXIT);
    wait for 10 * C_STEP;
    acknowledge;

    -------------------------------------------------- reset her şeye göre önceliklidir
    start_phase(PH_RESET);
    sensors(C_ENTRY, "10", 2);
    expect_refused("before the reset");
    rst <= '1';  wait for 3 * C_PERIOD;
    check(checks, entry_open = '1' and exit_open = '1' and total = 0 and flags = "000000"
          and denied = '0' and assigned_valid = '0', "IT-20", "reset: arms up, counts 0");
    emergency <= '1';  wait for 5 * C_PERIOD;
    check(checks, total = 0 and flags = "000000", "IT-20", "reset also wins over an emergency");
    emergency <= '0';
    rst <= '0';  wait for C_STEP;
    sensors(C_ENTRY, "00", 12);
    expect(0, "000000", "the vehicles inside are unknown after a reset");
    check(checks, entry_open = '0' and exit_open = '0', "IT-20", "idle");

    check(checks, not G_FORCE_FAIL, "FORCED", "intentional failure");
    report_pass("tb_capacity", checks);
    stop;
    wait;
  end process p_main;
end architecture sim;
