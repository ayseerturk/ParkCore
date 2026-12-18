-- AU: her gereksinim cümlesi için bir senaryo, gereksinimlerdeki sırayla.
--
-- PK-008C denetimi için yazıldı, tb_parkcore_top'tan bağımsızdır: referans model yoktur,
-- beklenen her değer 3 kat x 10 araç için elle yazılmıştır. Tasarım varsayılan boyutuyla
-- çalışır ve yalnızca portlarından görülür.
-- AU-07, AU-09 ve AU-12, gereksinim metninin yoruma açık bıraktığı yerlerdeki kararları ve
-- sınırları da kaydeder. Oradaki başarı "belgelendiği gibi davranıyor" demektir.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library std;
use std.env.all;

use work.parkcore_pkg.all;
use work.tb_support_pkg.all;

entity tb_assignment is
  generic (
    G_FORCE_FAIL : boolean := false
  );
end entity tb_assignment;

architecture sim of tb_assignment is
  constant C_PERIOD : time := 1 ms;                -- 1 kHz: bir clock bir milisaniyedir
  constant C_STEP   : time := 10 ms;               -- filtre ve synchronizer süresinden uzun

  signal clk : std_logic := '0';
  signal rst : std_logic := '1';

  -- Aracın gördüğü sensör çiftleri: 0 giriş, 1 çıkış, 2-4 katlar 1-3
  signal sensor_a, sensor_b   : std_logic_vector(4 downto 0) := (others => '0');
  signal emergency, alarm_ack : std_logic := '0';
  signal entry_open, exit_open, denied, assigned_valid : std_logic;
  signal full, count_valid, alarm : std_logic;
  signal assigned       : unsigned(1 downto 0);    -- varsayılan boyutun genişlikleri
  signal total, transit : unsigned(5 downto 0);
  signal floors         : unsigned(14 downto 0);
  signal percent        : unsigned(6 downto 0);
  signal level          : std_logic_vector(1 downto 0);
  signal flags          : std_logic_vector(5 downto 0);
begin
  clk <= not clk after C_PERIOD / 2;

  -- G_FLOORS ve G_FLOOR_CAPACITY verilmez: varsayılanlar 3 ve 10 olmalıdır.
  dut : entity work.parkcore_top
    generic map (G_CLK_HZ => 1000, G_FILTER_MS => 3, G_HOLD_OPEN_MS => 30,
                 G_CLOSE_TRAVEL_MS => 20, G_PASSAGE_TIMEOUT_MS => 400)
    port map (
      clk => clk, rst => rst,
      entry_sensor_a => sensor_a(0), entry_sensor_b => sensor_b(0),
      exit_sensor_a => sensor_a(1), exit_sensor_b => sensor_b(1),
      floor_sensor_a => sensor_a(4 downto 2), floor_sensor_b => sensor_b(4 downto 2),
      emergency => emergency, alarm_ack => alarm_ack,
      entry_barrier_open => entry_open, exit_barrier_open => exit_open, entry_denied => denied,
      assigned_floor => assigned, assigned_valid => assigned_valid,
      total_count => total, floor_counts => floors, transit_count => transit,
      occupancy_percent => percent, occupancy_level => level, garage_full => full,
      count_valid => count_valid, alarm => alarm, fault_flags => flags);

  p_main : process
    variable checks : natural := 0;

    constant C_ENTRY : natural := 0;
    constant C_EXIT  : natural := 1;

    -- Bir katın sensör çifti gereksinimlerdeki gibi yazılır: 1, 2, 3
    function ramp(floor : positive) return natural is
    begin
      return floor + 1;
    end function ramp;

    impure function on_floor(floor : positive) return natural is
    begin
      return to_integer(floors(floor * 5 - 1 downto (floor - 1) * 5));
    end function on_floor;

    procedure sensors(zone : natural; value : std_logic_vector(1 downto 0); steps : positive := 1) is
    begin
      sensor_a(zone) <= value(1);
      sensor_b(zone) <= value(0);
      wait for steps * C_STEP;
    end procedure sensors;

    procedure forward(zone : natural) is           -- A'dan B'ye
    begin
      sensors(zone, "10");  sensors(zone, "11");  sensors(zone, "01");  sensors(zone, "00");
    end procedure forward;

    procedure backward(zone : natural) is          -- B'den A'ya
    begin
      sensors(zone, "01");  sensors(zone, "11");  sensors(zone, "10");  sensors(zone, "00");
    end procedure backward;

    procedure leave_from(floor : positive) is
    begin
      backward(ramp(floor));
      forward(C_EXIT);
    end procedure leave_from;

    procedure expect(id : string; totals, floor_1, floor_2, floor_3 : natural; message : string) is
    begin
      check(checks, total = totals, id, message & ": total " & integer'image(to_integer(total)));
      check(checks, on_floor(1) = floor_1 and on_floor(2) = floor_2 and on_floor(3) = floor_3, id,
            message & ": floors " & integer'image(on_floor(1)) & " " & integer'image(on_floor(2))
            & " " & integer'image(on_floor(3)));
    end procedure expect;

    procedure restart is
    begin
      sensor_a <= (others => '0');  sensor_b <= (others => '0');
      emergency <= '0';  alarm_ack <= '0';
      rst <= '1';  wait for C_STEP;
      rst <= '0';  wait for 8 * C_STEP;            -- iki kol da iner
    end procedure restart;

    procedure acknowledge is
    begin
      alarm_ack <= '1';  wait for C_STEP;
      alarm_ack <= '0';  wait for C_STEP;
    end procedure acknowledge;

    type t_numbers is array (natural range <>) of natural;
    -- 0-30 araç için elle hesaplanmış ve aşağı yuvarlanmış yüzde
    constant C_PERCENT : t_numbers(0 to 30) :=
      (0, 3, 6, 10, 13, 16, 20, 23, 26, 30, 33, 36, 40, 43, 46,
       50, 53, 56, 60, 63, 66, 70, 73, 76, 80, 83, 86, 90, 93, 96, 100);
    -- 0-30 araç için seviye: %0-49, %50-79, %80-99, %100
    constant C_LEVEL : t_numbers(0 to 30) :=
      (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
       1, 1, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 2, 2, 3);
  begin
    wait for 130 us;                               -- sensörler hiçbir zaman clock kenarında değişmez

    ---------------------------------------------------------------- bir giriş, bir çıkış, 3 x 10
    restart;
    expect("AU-01", 0, 0, 0, 0, "empty after reset");
    check(checks, entry_open = '0' and exit_open = '0' and alarm = '0' and full = '0'
          and assigned_valid = '0', "AU-01", "idle outputs");

    ---------------------------------------------------------------- her kapıda bir bariyer ve A, B sensörleri
    sensors(C_ENTRY, "10");
    check(checks, entry_open = '1' and exit_open = '0', "AU-02", "only the entry opens");
    sensors(C_ENTRY, "11");
    sensors(C_EXIT, "10");
    check(checks, entry_open = '1' and exit_open = '1', "AU-02", "the exit works during an entry");
    sensors(C_EXIT, "00");
    sensors(C_ENTRY, "01");

    ---------------------------------------------------------------- yön, yalnızca tamamlanmış geçişler
    expect("AU-03", 0, 0, 0, 0, "not counted while a sensor is active");
    sensors(C_ENTRY, "00");
    expect("AU-03", 1, 0, 0, 0, "counted when the passage is complete");
    sensors(C_ENTRY, "10");  sensors(C_ENTRY, "00");                           -- A'da geri döner
    sensors(C_ENTRY, "10");  sensors(C_ENTRY, "11");  sensors(C_ENTRY, "10");  -- ikisinde de
    sensors(C_ENTRY, "00");
    sensors(C_ENTRY, "10");  sensors(C_ENTRY, "11");  sensors(C_ENTRY, "01");  -- B'de
    sensors(C_ENTRY, "11");  sensors(C_ENTRY, "10");  sensors(C_ENTRY, "00");
    expect("AU-03", 1, 0, 0, 0, "reversed passages are not counted");
    check(checks, alarm = '0', "AU-03", "turning back is not a fault");

    ---------------------------------------------------------------- kat sensörleri, toplam ve kat sayıları
    forward(ramp(2));
    expect("AU-04", 1, 0, 1, 0, "onto floor 2");
    backward(ramp(2));
    expect("AU-04", 1, 0, 0, 0, "off floor 2, still in the garage");
    forward(C_EXIT);
    expect("AU-04", 0, 0, 0, 0, "left");

    ---------------------------------------------------------------- yüzde, seviyeler, en boş kat, eşitlik
    for n in 1 to 30 loop
      sensors(C_ENTRY, "10");
      -- Eşit katlar: 1, sonra 2, sonra 3, sonra yine 1
      check(checks, assigned_valid = '1' and assigned = (n - 1) mod 3, "AU-05",
            "assigned floor of vehicle " & integer'image(n));
      sensors(C_ENTRY, "11");  sensors(C_ENTRY, "01");  sensors(C_ENTRY, "00");
      forward(ramp((n - 1) mod 3 + 1));
      check(checks, total = n, "AU-05", "total");
      check(checks, percent = C_PERCENT(n), "AU-05", "percentage at " & integer'image(n));
      check(checks, unsigned(level) = C_LEVEL(n), "AU-05", "level at " & integer'image(n));
      check(checks, (full = '1') = (n = 30), "AU-05", "full at " & integer'image(n));
    end loop;
    expect("AU-05", 30, 10, 10, 10, "full");

    ---------------------------------------------------------------- doluyken girişin reddedilmesi
    wait for 10 * C_STEP;
    sensors(C_ENTRY, "10", 100);                   -- bir saniye bekler
    check(checks, entry_open = '0' and denied = '1', "AU-06", "arm stays down, refused");
    check(checks, alarm = '0', "AU-06", "waiting is not a fault");
    backward(ramp(3));
    check(checks, denied = '1' and transit = 1, "AU-06", "a vehicle on the ramp is still in the garage");
    forward(C_EXIT);
    check(checks, entry_open = '1' and denied = '0' and assigned = 2, "AU-06",
          "admitted to floor 3 after one vehicle has left");
    sensors(C_ENTRY, "11");  sensors(C_ENTRY, "01");  sensors(C_ENTRY, "00");
    expect("AU-06", 30, 10, 10, 9, "30 again");

    -- Karar A09: kol son aracın arkasında hâlâ yukarıdadır. A'daki bir araç kolun altında
    -- olabilir; bu yüzden kol yukarıda kalır ve ışık reddeder.
    sensors(C_ENTRY, "10", 10);
    check(checks, entry_open = '1' and denied = '1' and assigned = 2, "AU-07",
          "full, arm still up: refused by the sign only");
    sensors(C_ENTRY, "00", 1);
    wait until entry_open = '0' for 1 sec;         -- kol inmeye başlar
    check(checks, entry_open = '0', "AU-07", "arm closes when the vehicle backs away");
    sensors(C_ENTRY, "10");
    check(checks, entry_open = '1' and denied = '1', "AU-07", "full, arm coming down: reopens, refused");
    sensors(C_ENTRY, "00", 10);
    forward(ramp(3));
    expect("AU-07", 30, 10, 10, 10, "nobody entered");

    ---------------------------------------------------------------- eşit olmayan katlarda en boş kat
    leave_from(2);  leave_from(2);  leave_from(3);
    sensors(C_ENTRY, "10");
    check(checks, assigned = 1, "AU-08", "10, 8, 9: floor 2");
    sensors(C_ENTRY, "00");
    leave_from(3);
    wait for 10 * C_STEP;
    sensors(C_ENTRY, "10");
    check(checks, assigned = 1, "AU-08", "10, 8, 8: tie goes to floor 2");
    sensors(C_ENTRY, "00");
    expect("AU-08", 26, 10, 8, 8, "before the burst");

    -- Karar A08: "en boş", gerçekten katta bulunan araçlar demektir. İlki katına varmadan
    -- giren birkaç araç aynı katı alır.
    for n in 1 to 4 loop
      forward(C_ENTRY);
      check(checks, assigned = 1, "AU-09", "floors unchanged: floor 2 again");
    end loop;
    for n in 1 to 3 loop forward(ramp(2)); end loop;   -- hepsi ışığa uyar
    expect("AU-09", 30, 10, 11, 8, "floor 2 above its capacity while floor 3 has space");
    check(checks, alarm = '1' and flags = "001000" and count_valid = '1', "AU-09",
          "reported as OVER_CAPACITY, counts exact");
    restart;

    ---------------------------------------------------------------- bariyer hiçbir zaman aracın üstüne kapanmaz
    for gate in C_ENTRY to C_EXIT loop
      for place in 0 to 2 loop                     -- A'da, kolun altında, B'de durur
        sensors(gate, "10");
        if place >= 1 then sensors(gate, "11"); end if;
        if place = 2 then sensors(gate, "01"); end if;
        for i in 1 to 30 loop                      -- bekleme süresinin on katı
          wait for C_STEP;
          check(checks, (gate = C_ENTRY and entry_open = '1') or (gate = C_EXIT and exit_open = '1'),
                "AU-10", "arm stays up over a standing vehicle");
        end loop;
        if place = 2 then sensors(gate, "11"); end if;
        if place >= 1 then sensors(gate, "10"); end if;
        sensors(gate, "00", 10);
        check(checks, entry_open = '0' and exit_open = '0', "AU-10", "closes when the zone is clear");
      end loop;
    end loop;
    expect("AU-10", 0, 0, 0, 0, "all of them backed out");

    ---------------------------------------------------------------- hatalı sensörler alarm verir
    for zone in 0 to 4 loop                        -- her çiftte iki sensör aynı anda
      sensors(zone, "11");
      check(checks, alarm = '1' and flags = "000001", "AU-11", "impossible order at pair " & integer'image(zone));
      sensors(zone, "00", 10);
      acknowledge;
      check(checks, alarm = '0', "AU-11", "acknowledged");
    end loop;
    for zone in 0 to 4 loop                        -- aktif kalan bir sensör
      sensors(zone, "10", 45);
      check(checks, alarm = '1' and flags = "000010", "AU-11", "stuck sensor at pair " & integer'image(zone));
      sensors(zone, "00", 10);
      acknowledge;
    end loop;

    -- Belgelenmiş sınır: hiç tepki vermeyen bir sensör geri dönen bir araç gibi görünür.
    forward(C_ENTRY);
    sensors(ramp(1), "10");  sensors(ramp(1), "00");   -- 1. katın B sensörü ölü
    forward(C_EXIT);
    expect("AU-12", 0, 0, 0, 0, "the vehicle was never counted on floor 1");
    check(checks, alarm = '0', "AU-12", "a dead floor sensor raises no alarm");
    restart;

    ---------------------------------------------------------------- acil durumda bariyerler açık kalır
    emergency <= '1';  wait for 5 * C_PERIOD;                                  -- ikisi de kapalı
    check(checks, entry_open = '1' and exit_open = '1', "AU-13", "both open");
    for i in 1 to 100 loop
      wait for C_STEP;
      check(checks, entry_open = '1' and exit_open = '1', "AU-13", "both stay open");
    end loop;
    forward(C_ENTRY);
    expect("AU-13", 1, 0, 0, 0, "still counted");
    check(checks, entry_open = '1' and exit_open = '1', "AU-13", "open after a vehicle");
    emergency <= '0';
    wait until entry_open = '0' for 1 sec;                                     -- kapanıyor
    emergency <= '1';  wait for 5 * C_PERIOD;
    check(checks, entry_open = '1' and exit_open = '1', "AU-13", "opens while closing");
    emergency <= '0';  wait for 10 * C_STEP;
    check(checks, entry_open = '0' and exit_open = '0', "AU-13", "normal operation afterwards");

    check(checks, not G_FORCE_FAIL, "FORCED", "intentional failure");
    report_pass("tb_assignment", checks);
    stop;
    wait;
  end process p_main;
end architecture sim;
