-- FN: F-02 ile F-04 arasındaki mühendislik bulgularının kanıtı (docs/architecture/ENGINEERING_FINDINGS.md).
-- 3 x 10, kısa süreler, yalnızca portlar. Aksi belirtilmedikçe araçlar kola ve ışığa uyar.
--
--   FN-02  dolu bir garaja ardışık gelişler, sonra kurallara uyan sürücülerin rastgele
--          trafiği: toplam hiçbir zaman kapasiteyi aşmaz
--   FN-03  bir sürücünün ne sıklıkla boş yeri olmayan bir kata gönderildiğini ölçer
--   FN-04  her sensör, 0'da takılı, 1'de takılı ya da yer değiştirmiş: hangi bayraklar görünür?

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library std;
use std.env.all;

use work.tb_support_pkg.all;

entity tb_findings is
  generic (
    G_SEED       : positive := 1;
    G_STEPS      : natural  := 20000;
    G_FORCE_FAIL : boolean  := false
  );
end entity tb_findings;

architecture sim of tb_findings is
  constant C_PERIOD : time := 1 ms;
  constant C_STEP   : time := 12 ms;
  constant C_ENTRY  : natural := 0;
  constant C_EXIT   : natural := 1;
  constant C_RAMP   : natural := 2;                -- 1. kat; rampalar 2-4

  type t_part is (PT_ARRIVALS, PT_TRAFFIC, PT_FAULTS);
  signal part : t_part := PT_ARRIVALS;             -- dalga biçimi için etiket

  signal clk : std_logic := '0';
  signal rst : std_logic := '1';
  -- Araçların gerçek konumları ve hatalı sensörlerin bunlardan çıkardığı değerler
  signal true_a, true_b : std_logic_vector(4 downto 0) := (others => '0');
  signal raw_a, raw_b   : std_logic_vector(4 downto 0);
  type t_fault is (HEALTHY, A_STUCK_0, B_STUCK_0, A_STUCK_1, B_STUCK_1, SWAPPED);
  signal fault      : t_fault := HEALTHY;
  signal fault_zone : natural range 0 to 4 := 0;

  signal entry_open, exit_open, denied, assigned_valid, full, count_valid, alarm : std_logic;
  signal assigned       : unsigned(1 downto 0);
  signal total, transit : unsigned(5 downto 0);
  signal floors         : unsigned(14 downto 0);
  signal percent        : unsigned(6 downto 0);
  signal level          : std_logic_vector(1 downto 0);
  signal flags          : std_logic_vector(5 downto 0);
begin
  clk <= not clk after C_PERIOD / 2;

  p_sensors : process (all)
  begin
    raw_a <= true_a;
    raw_b <= true_b;
    case fault is
      when HEALTHY   => null;
      when A_STUCK_0 => raw_a(fault_zone) <= '0';
      when B_STUCK_0 => raw_b(fault_zone) <= '0';
      when A_STUCK_1 => raw_a(fault_zone) <= '1';
      when B_STUCK_1 => raw_b(fault_zone) <= '1';
      when SWAPPED   => raw_a(fault_zone) <= true_b(fault_zone);
                        raw_b(fault_zone) <= true_a(fault_zone);
    end case;
  end process p_sensors;

  dut : entity work.parkcore_top
    generic map (G_CLK_HZ => 1000, G_FILTER_MS => 3, G_HOLD_OPEN_MS => 30,
                 G_CLOSE_TRAVEL_MS => 20, G_PASSAGE_TIMEOUT_MS => 400)
    port map (
      clk => clk, rst => rst,
      entry_sensor_a => raw_a(0), entry_sensor_b => raw_b(0),
      exit_sensor_a => raw_a(1), exit_sensor_b => raw_b(1),
      floor_sensor_a => raw_a(4 downto 2), floor_sensor_b => raw_b(4 downto 2),
      emergency => '0', alarm_ack => '0',
      entry_barrier_open => entry_open, exit_barrier_open => exit_open, entry_denied => denied,
      assigned_floor => assigned, assigned_valid => assigned_valid,
      total_count => total, floor_counts => floors, transit_count => transit,
      occupancy_percent => percent, occupancy_level => level, garage_full => full,
      count_valid => count_valid, alarm => alarm, fault_flags => flags);

  p_main : process
    variable checks : natural := 0;
    variable seed1, seed2 : positive := G_SEED;

    procedure sensors(zone : natural; value : std_logic_vector(1 downto 0); steps : positive := 1) is
    begin
      true_a(zone) <= value(1);
      true_b(zone) <= value(0);
      wait for steps * C_STEP;
    end procedure sensors;

    procedure restart is
    begin
      true_a <= (others => '0');
      true_b <= (others => '0');
      rst <= '1';  wait for C_STEP;
      rst <= '0';  wait for 8 * C_STEP;
    end procedure restart;

    -- Açık bir kol ve ret olmamasını en fazla iki saniye bekleyen bir sürücü.
    procedure drive(zone : natural; passed : out boolean) is
      variable open_now : boolean;
    begin
      passed := false;
      sensors(zone, "10");
      for i in 1 to 166 loop
        open_now := (zone /= C_ENTRY or (entry_open = '1' and denied = '0'))
                    and (zone /= C_EXIT or exit_open = '1');
        exit when open_now;
        wait for C_STEP;
      end loop;
      if open_now then
        sensors(zone, "11");
        sensors(zone, "01");
        passed := true;
      end if;
      sensors(zone, "00");
    end procedure drive;

    procedure drive_off_floor is
    begin
      sensors(C_RAMP, "01");  sensors(C_RAMP, "11");  sensors(C_RAMP, "10");  sensors(C_RAMP, "00");
    end procedure drive_off_floor;

    ------------------------------------------------------------------ FN-02, FN-03
    procedure consecutive_arrivals is
      variable ok : boolean;
    begin
      restart;
      for n in 1 to 29 loop
        drive(C_ENTRY, ok);
      end loop;
      check(checks, total = 29 and full = '0', "FN-02", "one place left");
      -- Kapıda hiç beklemeden art arda üç araç
      sensors(C_ENTRY, "10");
      check(checks, entry_open = '1' and denied = '0', "FN-02", "vehicle 30 is admitted");
      sensors(C_ENTRY, "11");  sensors(C_ENTRY, "01");  sensors(C_ENTRY, "00");
      check(checks, total = 30 and full = '1', "FN-02", "counted before the next vehicle is at A");
      sensors(C_ENTRY, "10");
      check(checks, denied = '1' and entry_open = '1', "FN-02", "vehicle 31: refused, arm kept up over it");
      check(checks, total = 30 and flags = "000000", "FN-02", "a refused vehicle changes no counter");
      sensors(C_ENTRY, "00");                      -- geri çekilir
      drive(C_ENTRY, ok);                          -- 32. araç bekler ve vazgeçer
      check(checks, not ok and total = 30 and alarm = '1' and flags = "000010", "FN-02",
            "it blocked the open gate until the timeout: staff is called");
      wait for 10 * C_STEP;
      check(checks, entry_open = '0', "FN-02", "arm down when the zone is clear");
      -- Kol yukarıdayken ışığa uymayan bir sürücü, 30'un üstüne çıkmanın tek yoludur
      restart;
      for n in 1 to 30 loop drive(C_ENTRY, ok); end loop;
      sensors(C_ENTRY, "10");
      check(checks, denied = '1', "FN-02", "refused");
      sensors(C_ENTRY, "11");  sensors(C_ENTRY, "01");  sensors(C_ENTRY, "00");
      check(checks, total = 31 and flags = "001000" and count_valid = '1', "FN-02",
            "counted and reported, not hidden");
      drive(C_EXIT, ok);
      check(checks, total = 30, "FN-02", "the exit corrects the total");
    end procedure consecutive_arrivals;

    type t_numbers is array (0 to 2) of natural;
    type t_place is record
      busy    : boolean;
      forward : boolean;
      place   : natural;                           -- 1: A'da, 2: ikisinde de, 3: B'de
    end record t_place;
    type t_places is array (0 to 4) of t_place;


    -- Aynı adımda istenen sayıda bölge etkin olur. Her sürücü ışığa uyar.
    procedure obedient_traffic is
      constant C_A : std_logic_vector(0 to 4) := "01100";
      constant C_B : std_logic_vector(0 to 4) := "00110";
      variable zone : t_places := (others => (false, true, 0));
      variable heading, parked : t_numbers := (others => 0);
      variable leaving, target, admitted, no_place, above : natural := 0;
      variable r : real;
    begin
      restart;
      for s in 1 to G_STEPS loop
        for z in zone'range loop
          uniform(seed1, seed2, r);
          if not zone(z).busy then
            if z = C_ENTRY then
              zone(z) := (r < 0.2, true, 1);
            elsif z = C_EXIT then
              if leaving > 0 and r < 0.2 then
                zone(z) := (true, true, 1);
                leaving := leaving - 1;
              end if;
            elsif heading(z - C_RAMP) > 0 and r < 0.1 then
              zone(z) := (true, true, 1);
              heading(z - C_RAMP) := heading(z - C_RAMP) - 1;
            elsif parked(z - C_RAMP) > 0 and r > 0.985 then
              zone(z) := (true, false, 3);
              parked(z - C_RAMP) := parked(z - C_RAMP) - 1;
            end if;
          elsif z = C_ENTRY and zone(z).place = 1 and (entry_open = '0' or denied = '1') then
            if r < 0.05 then zone(z).busy := false; end if;      -- reddedildi, vazgeçer
          elsif z = C_ENTRY and zone(z).place = 1 and r < 0.1 then
            zone(z).busy := false;                                   -- kabul edildi ama geri döner
          elsif z = C_EXIT and zone(z).place = 1 and exit_open = '0' then
            null;
          elsif zone(z).forward then
            zone(z).place := zone(z).place + 1;
            if z = C_ENTRY and zone(z).place = 2 then target := to_integer(assigned); end if;
            if zone(z).place = 4 then
              zone(z).busy := false;
              if z = C_ENTRY then
                admitted := admitted + 1;
                if parked(target) + heading(target) >= 10 then no_place := no_place + 1; end if;
                heading(target) := heading(target) + 1;
              elsif z >= C_RAMP then
                parked(z - C_RAMP) := parked(z - C_RAMP) + 1;
                if parked(z - C_RAMP) > 10 then above := above + 1; end if;
              end if;
            end if;
          else
            zone(z).place := zone(z).place - 1;
            if zone(z).place = 0 then
              zone(z).busy := false;
              leaving := leaving + 1;
            end if;
          end if;
          true_a(z) <= '0';
          true_b(z) <= '0';
          if zone(z).busy then
            true_a(z) <= C_A(zone(z).place);
            true_b(z) <= C_B(zone(z).place);
          end if;
        end loop;
        wait for C_STEP;
        check(checks, total <= 30, "FN-02", "obedient drivers never exceed the capacity");
        check(checks, count_valid = '1', "FN-02", "counters stay consistent");
      end loop;
      report "FN-03 MEASURED: admitted=" & integer'image(admitted)
             & " sent_to_a_floor_without_a_free_place=" & integer'image(no_place)
             & " arrivals_above_floor_capacity=" & integer'image(above);
    end procedure obedient_traffic;

    ------------------------------------------------------------------ FN-04
    -- Bir araç girer, 1. kata çıkar, oradan ayrılır ve garajdan çıkar; sonra ikinci bir
    -- araç; sonra zaman aşımından daha uzun süre hiçbir şey hareket etmez. İki turdan ve
    -- sessiz süreden sonraki bayrakları ve son toplamı döndürür.
    procedure inject(zone : natural; kind : t_fault; both, late : out std_logic_vector(5 downto 0);
                     service : out boolean; final_total : out natural) is
      variable ok_in, ok_out : boolean;
    begin
      fault <= HEALTHY;
      restart;
      fault_zone <= zone;
      fault      <= kind;
      wait for C_STEP;
      service := true;
      for trip in 1 to 2 loop
        drive(C_ENTRY, ok_in);
        if ok_in then
          drive(C_RAMP, ok_out);
          drive_off_floor;
          drive(C_EXIT, ok_out);
        end if;
        service := service and ok_in and ok_out;
      end loop;
      both := flags;
      final_total := to_integer(total);
      wait for 45 * C_STEP;
      late  := flags;
      fault <= HEALTHY;
    end procedure inject;

    type t_expectation is record
      zone    : natural;
      kind    : t_fault;
      both    : std_logic_vector(5 downto 0);      -- iki araçtan sonraki bayraklar
      late    : std_logic_vector(5 downto 0);      -- sessiz süreden sonraki bayraklar
      service : boolean;                           -- iki araç da geçebildi
      total   : natural;                           -- sayılan; gerçek değer 2 (içeride kalmış) ya da 0
    end record t_expectation;
    type t_expectations is array (natural range <>) of t_expectation;
    -- Bayraklar: TRANSIT, WRONG_WAY, OVER_CAPACITY, COUNT_INTEGRITY, TIMEOUT, SEQUENCE
    constant C_EXPECTED : t_expectations := (
      (0, HEALTHY,   "000000", "000000", true,  0),
      (0, A_STUCK_0, "000000", "000000", false, 0),
      (0, B_STUCK_0, "100100", "100100", true,  0),
      (0, A_STUCK_1, "100100", "100110", true,  0),
      (0, B_STUCK_1, "000010", "000010", false, 0),
      (0, SWAPPED,   "000010", "000010", false, 0),
      (1, HEALTHY,   "000000", "000000", true,  0),
      (1, A_STUCK_0, "000000", "000000", false, 2),
      (1, B_STUCK_0, "000000", "000000", true,  2),
      (1, A_STUCK_1, "000000", "000010", true,  2),
      (1, B_STUCK_1, "000010", "000010", false, 2),
      (1, SWAPPED,   "000010", "000010", false, 2),
      (2, HEALTHY,   "000000", "000000", true,  0),
      (2, A_STUCK_0, "000000", "000000", true,  0),
      (2, B_STUCK_0, "000000", "000000", true,  0),
      (2, A_STUCK_1, "000000", "000010", true,  0),
      (2, B_STUCK_1, "000000", "000010", true,  0),
      (2, SWAPPED,   "100100", "100100", true,  0)
    );
    variable both, late  : std_logic_vector(5 downto 0);
    variable service     : boolean;
    variable final_total : natural;
  begin
    wait for 130 us;                               -- sensörler hiçbir zaman clock kenarında değişmez
    consecutive_arrivals;
    part <= PT_TRAFFIC;
    obedient_traffic;

    part <= PT_FAULTS;
    for i in C_EXPECTED'range loop
      inject(C_EXPECTED(i).zone, C_EXPECTED(i).kind, both, late, service, final_total);
      report "FN-04 MEASURED: zone " & integer'image(C_EXPECTED(i).zone) & " " & t_fault'image(C_EXPECTED(i).kind)
             & " both=" & to_string(both) & " late=" & to_string(late)
             & " service=" & boolean'image(service) & " total=" & integer'image(final_total);
      check(checks, both = C_EXPECTED(i).both, "FN-04", "flags of case " & integer'image(i));
      check(checks, late = C_EXPECTED(i).late, "FN-04", "late flags of case " & integer'image(i));
      check(checks, service = C_EXPECTED(i).service, "FN-04", "service of case " & integer'image(i));
      check(checks, final_total = C_EXPECTED(i).total, "FN-04", "total of case " & integer'image(i));
    end loop;

    check(checks, not G_FORCE_FAIL, "FORCED", "intentional failure");
    report_pass("tb_findings", checks);
    stop;
    wait;
  end process p_main;
end architecture sim;
