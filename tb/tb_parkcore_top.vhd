-- IT: sistemin tamamı; yalnızca ham sensörlerle sürülür, yalnızca portlardan okunur.
--
-- Referans model: her sensör bölgesinde en fazla bir rijit araç bulunur ve bu aracın
-- bir konumu vardır. Sensörler konumdan türetilir; araç öbür taraftan çıktığında geçiş
-- tamamlanmış olur. Model hiçbir FSM'i ve hiçbir DUT sinyalini bilmez; yalnızca gerçek
-- bir sürücünün de göreceği bariyer komutlarını kullanır.
--
-- Zaman adımlarla ilerler. Bir adımda her araç bir birim hareket edebilir; böylece
-- istenen sayıda bölge aynı anda etkin olabilir. Bir adımdaki bütün sensör kenarları
-- kontak sıçramasıyla birlikte aynı anda olur. Her adımın sonunda bütün çıkışlar karşılaştırılır.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library std;
use std.env.all;

use work.parkcore_pkg.all;
use work.tb_support_pkg.all;

entity tb_parkcore_top is
  generic (
    G_FLOORS       : integer  := 3;
    G_CAPACITY     : integer  := 10;
    G_CLK_HZ       : integer  := 1000;
    G_FILTER       : integer  := 3;
    G_SEED         : positive := 1;
    G_DIRECTED     : boolean  := true;
    G_RANDOM_STEPS : natural  := 0;
    G_RESERVATION  : boolean  := false;    -- true: floor_allocator'ın isteğe bağlı modu (D-034)
    G_FORCE_FAIL   : boolean  := false
  );
end entity tb_parkcore_top;

architecture sim of tb_parkcore_top is
  constant C_PERIOD     : time     := 1 sec / G_CLK_HZ;
  constant C_STEP       : time     := 12 ms;
  constant C_HOLD_MS    : positive := 30;
  constant C_TRAVEL_MS  : positive := 20;
  constant C_TIMEOUT_MS : positive := 400;
  -- Sıçrama, filtre, synchronizer ve register'lar
  constant C_LATENCY    : time     := 1 ms + G_FILTER * 1 ms + 5 * C_PERIOD;

  constant C_ZONES   : positive := G_FLOORS + 2;    -- 0 giriş, 1 çıkış, 2 + n kat n
  constant C_NOMINAL : positive := G_FLOORS * G_CAPACITY;
  constant C_TOTAL_W : positive := total_count_width(G_FLOORS, G_CAPACITY);
  constant C_FLOOR_W : positive := floor_count_width(G_CAPACITY);
  constant C_TOTAL_MAX : positive := 2 ** C_TOTAL_W - 1;

  type t_phase is (PH_START, PH_IT01, PH_IT02, PH_IT03, PH_IT04, PH_IT05, PH_IT06, PH_IT07,
                   PH_IT08, PH_IT09, PH_IT10, PH_IT11, PH_IT12, PH_IT13, PH_IT14, PH_IT15,
                   PH_IT16, PH_IT17, PH_IT18);
  signal phase : t_phase := PH_START;

  signal clk : std_logic := '0';
  signal rst : std_logic := '1';
  signal raw_a, raw_b : std_logic_vector(C_ZONES - 1 downto 0) := (others => '0');
  signal emergency, alarm_ack : std_logic := '0';
  signal entry_open, exit_open, denied : std_logic;
  signal assigned       : unsigned(floor_index_width(G_FLOORS) - 1 downto 0);
  signal assigned_valid : std_logic;
  signal total, transit : unsigned(C_TOTAL_W - 1 downto 0);
  signal floors         : unsigned(G_FLOORS * C_FLOOR_W - 1 downto 0);
  signal percent        : unsigned(6 downto 0);
  signal level          : std_logic_vector(1 downto 0);
  signal full, count_valid, alarm : std_logic;
  signal flags          : std_logic_vector(5 downto 0);

  -- Bariyer izleyicisi için modelden gelenler
  signal occupied_since : time := 0 ns;             -- giriş bölgesi
  signal exit_since     : time := 0 ns;
  signal entry_clear, exit_clear : boolean := true;

  signal total_changes, floor_changes : natural := 0;
begin
  clk <= not clk after C_PERIOD / 2;

  dut : entity work.parkcore_top
    generic map (
      G_FLOORS => G_FLOORS, G_FLOOR_CAPACITY => G_CAPACITY, G_CLK_HZ => G_CLK_HZ,
      G_FILTER_MS => G_FILTER, G_HOLD_OPEN_MS => C_HOLD_MS, G_CLOSE_TRAVEL_MS => C_TRAVEL_MS,
      G_PASSAGE_TIMEOUT_MS => C_TIMEOUT_MS, G_RESERVATION_EN => G_RESERVATION)
    port map (
      clk => clk, rst => rst,
      entry_sensor_a => raw_a(0), entry_sensor_b => raw_b(0),
      exit_sensor_a => raw_a(1), exit_sensor_b => raw_b(1),
      floor_sensor_a => raw_a(C_ZONES - 1 downto 2), floor_sensor_b => raw_b(C_ZONES - 1 downto 2),
      emergency => emergency, alarm_ack => alarm_ack,
      entry_barrier_open => entry_open, exit_barrier_open => exit_open, entry_denied => denied,
      assigned_floor => assigned, assigned_valid => assigned_valid,
      total_count => total, floor_counts => floors, transit_count => transit,
      occupancy_percent => percent, occupancy_level => level, garage_full => full,
      count_valid => count_valid, alarm => alarm, fault_flags => flags);

  -- Bir kenarda birkaç sayacın değişmesi, bütün vektörün tek bir değişimidir.
  p_changes : process (total, floors)
  begin
    if total'event  then total_changes <= total_changes + 1; end if;
    if floors'event then floor_changes <= floor_changes + 1; end if;
  end process p_changes;

  -- Bir komut ancak bölge bekleme süresi boyunca boş kaldıysa "kapalı"ya dönebilir.
  -- Algılama gecikmesinden daha kısa süre önce gelen bir araç henüz bilinemez.
  p_barriers : process (entry_open, exit_open)
  begin
    if falling_edge(entry_open) then
      assert emergency = '0' or emergency'last_event < 4 * C_PERIOD
        report "CHECK_FAILED IT-SAFE: entry closes in an emergency" severity error;
      assert entry_clear or now - occupied_since < C_LATENCY
        report "CHECK_FAILED IT-SAFE: entry closes on a detected vehicle" severity error;
    end if;
    if falling_edge(exit_open) then
      assert emergency = '0' or emergency'last_event < 4 * C_PERIOD
        report "CHECK_FAILED IT-SAFE: exit closes in an emergency" severity error;
      assert exit_clear or now - exit_since < C_LATENCY
        report "CHECK_FAILED IT-SAFE: exit closes on a detected vehicle" severity error;
    end if;
  end process p_barriers;

  p_main : process
    variable checks : natural := 0;
    variable seed1, seed2 : positive := G_SEED;

    ------------------------------------------------------------------ araçlar
    -- Ön uç konumu: -1 A tarafında dışarıda bekler, 6 B tarafında gitmiştir.
    -- Uzunluk 4, A sensörü 0'da, B sensörü 2'de: A 0..3 ile, B 2..5 ile örtülür.
    constant C_BEFORE : integer := -1;
    constant C_AFTER  : integer := 6;
    type t_vehicle is record
      present : boolean;
      from_a  : boolean;
      front   : integer range -1 to 6;
    end record t_vehicle;
    type t_vehicles is array (0 to C_ZONES - 1) of t_vehicle;
    type t_moves is array (0 to C_ZONES - 1) of integer range -1 to 1;
    variable vehicles : t_vehicles := (others => (false, true, -1));
    variable moves    : t_moves := (others => 0);

    ------------------------------------------------------------------ referans
    -- natural değil integer: XSim 2022.2 "0 - 1" ifadesini başlangıç değerlerinden hesaplar ve durur.
    -- Negatif bir değer çıkışlarla karşılaştırmada yine de hata verir.
    type t_counts is array (0 to G_FLOORS - 1) of integer;
    variable ref_total  : integer := 0;
    variable ref_floor  : t_counts := (others => 0);
    variable ref_booked : t_counts := (others => 0);   -- rezervasyonlar, varsayılan modda 0
    variable ref_flags  : std_logic_vector(5 downto 0) := (others => '0');
    variable ref_assigned       : natural := 0;
    variable ref_assigned_valid : boolean := false;
    variable has_floor  : boolean := false;        -- giriş bölgesindeki araca atama yapıldı
    variable tracking   : boolean := true;         -- bir sensör bozukken false
    variable entry_was_open, exit_was_open : boolean := true;
    variable entry_idle, exit_idle         : natural := 0;   -- açmak için neden olmayan adımlar
    variable passages, aborted, admissions, steps : natural := 0;

    function emptiest(counts : t_counts) return natural is
      variable best : natural := 0;
    begin
      for n in counts'range loop                   -- en küçük değere sahip en alt kat
        if counts(n) < counts(best) then best := n; end if;
      end loop;
      return best;
    end function emptiest;

    -- İsteğe bağlı modun kuralı: boş yeri olan ve yükü en düşük kat
    function least_loaded(counts, booked : t_counts) return natural is
      variable best : integer := -1;
    begin
      for n in counts'range loop
        if counts(n) < G_CAPACITY then
          if best < 0 then
            best := n;
          elsif counts(n) + booked(n) < counts(best) + booked(best) then
            best := n;
          end if;
        end if;
      end loop;
      return maximum(best, 0);
    end function least_loaded;

    impure function choice_now return natural is
    begin
      if G_RESERVATION then return least_loaded(ref_floor, ref_booked); end if;
      return emptiest(ref_floor);
    end function choice_now;

    function pattern(v : t_vehicle) return std_logic_vector is
      variable result : std_logic_vector(1 downto 0) := "00";
    begin
      if v.present and v.front >= 0 and v.front <= 3 then result(1) := '1'; end if;
      if v.present and v.front >= 2 and v.front <= 5 then result(0) := '1'; end if;
      return result;
    end function pattern;

    impure function floor_value(n : natural) return natural is
    begin
      return to_integer(floors((n + 1) * C_FLOOR_W - 1 downto n * C_FLOOR_W));
    end function floor_value;

    impure function floor_sum return natural is
      variable sum : natural := 0;
    begin
      for n in ref_floor'range loop sum := sum + ref_floor(n); end loop;
      return sum;
    end function floor_sum;

    -- Araç bulunan en alt kat. Kapasite 1 iken 1. kat her zaman dolu değildir.
    impure function occupied_floor return natural is
    begin
      for n in ref_floor'range loop
        if ref_floor(n) > 0 then return n; end if;
      end loop;
      report "CHECK_FAILED IT-REF: scenario error: no floor holds a vehicle" severity failure;
      return 0;
    end function occupied_floor;

    impure function exceeded return boolean is
    begin
      for n in ref_floor'range loop
        if ref_floor(n) > G_CAPACITY then return true; end if;
      end loop;
      return ref_total > C_NOMINAL;
    end function exceeded;

    -- Rezervasyonlar rampalar boşaldığında ya da garajda yer olduğu hâlde rezervasyonlarla hiçbir
    -- kat boş görünmediğinde sona erer.
    procedure clear_reservations is
      variable floor_left, floor_free : boolean := false;
    begin
      for n in ref_floor'range loop
        floor_left := floor_left or ref_floor(n) + ref_booked(n) < G_CAPACITY;
        floor_free := floor_free or ref_floor(n) < G_CAPACITY;
      end loop;
      if ref_total <= floor_sum or (not floor_left and floor_free and ref_total < C_NOMINAL) then
        ref_booked := (others => 0);
      end if;
    end procedure clear_reservations;

    procedure compare_outputs is
      variable expected_level : std_logic_vector(1 downto 0);
    begin
      for n in ref_floor'range loop
        assert floor_value(n) = ref_floor(n)
          report "CHECK_FAILED IT-REF: floor " & integer'image(n + 1) & ": expected "
                 & integer'image(ref_floor(n)) & ", got " & integer'image(floor_value(n))
          severity error;
      end loop;
      check(checks, to_integer(total) = ref_total, "IT-REF", "total: expected "
            & integer'image(ref_total) & ", got " & integer'image(to_integer(total)));
      check(checks, to_integer(transit) = ref_total - floor_sum, "IT-REF", "transit");
      check(checks, count_valid = '1', "IT-REF", "count_valid");
      check(checks, to_integer(percent) = minimum(100, ref_total * 100 / C_NOMINAL),
            "IT-REF", "percent");
      if ref_total >= C_NOMINAL then           expected_level := "11";
      elsif ref_total * 10 >= C_NOMINAL * 8 then expected_level := "10";
      elsif ref_total * 2 >= C_NOMINAL then    expected_level := "01";
      else                                     expected_level := "00";
      end if;
      check(checks, level = expected_level, "IT-REF", "level");
      check(checks, (full = '1') = (ref_total >= C_NOMINAL), "IT-REF", "full");
      check(checks, flags = ref_flags, "IT-REF", "fault flags: expected "
            & to_string(ref_flags) & ", got " & to_string(flags));
      check(checks, (alarm = '1') = (ref_flags /= "000000"), "IT-REF", "alarm");
      check(checks, (assigned_valid = '1') = ref_assigned_valid
            and (not ref_assigned_valid or to_integer(assigned) = ref_assigned),
            "IT-REF", "assigned floor: expected " & integer'image(ref_assigned + 1)
            & ", got " & integer'image(to_integer(assigned) + 1));
    end procedure compare_outputs;

    procedure compare_gates is
      constant C_IDLE_STEPS : positive :=
        ((C_HOLD_MS + C_TRAVEL_MS) * 1 ms + 4 * C_LATENCY) / C_STEP + 1;
      variable entry_pattern, exit_pattern : std_logic_vector(1 downto 0);
      variable waiting : boolean;                  -- A'da, reddedildi
    begin
      entry_pattern := pattern(vehicles(0));
      exit_pattern  := pattern(vehicles(1));
      waiting := entry_pattern = "10" and vehicles(0).from_a and not has_floor;

      if emergency = '1' then
        check(checks, entry_open = '1' and exit_open = '1', "IT-GATE", "both open in an emergency");
        check(checks, denied = '0', "IT-GATE", "no refusal in an emergency");
      else
        check(checks, (denied = '1') = waiting, "IT-GATE", "refusal sign");
      end if;
      if entry_pattern /= "00" and (entry_was_open or has_floor) then
        check(checks, entry_open = '1', "IT-GATE", "entry stays open on a vehicle");
      end if;
      if exit_pattern /= "00" and (exit_was_open or exit_pattern = "10") then
        check(checks, exit_open = '1', "IT-GATE", "exit open on a vehicle");
      end if;

      if entry_pattern /= "00" and entry_open = '1' then entry_idle := 0; end if;
      if entry_pattern = "00" or entry_open = '0' then entry_idle := entry_idle + 1; end if;
      if exit_pattern /= "00" then exit_idle := 0; else exit_idle := exit_idle + 1; end if;
      if emergency = '1' or rst = '1' then
        entry_idle := 0;
        exit_idle  := 0;
      end if;
      if entry_idle >= C_IDLE_STEPS then
        check(checks, entry_open = '0', "IT-GATE", "entry closed when idle or refused");
      end if;
      if exit_idle >= C_IDLE_STEPS then
        check(checks, exit_open = '0', "IT-GATE", "exit closed when idle");
      end if;
      entry_was_open := entry_open = '1';
      exit_was_open  := exit_open = '1';
    end procedure compare_gates;

    ------------------------------------------------------------------ bir adım
    procedure step is
      variable before_total : natural;
      variable before_choice : natural;
      variable old_a, old_b, new_a, new_b : std_logic_vector(C_ZONES - 1 downto 0);
      variable p : std_logic_vector(1 downto 0);
      variable left_b, left_a : boolean;
      variable move : integer;
      variable entered : boolean := false;                     -- atamalı
    begin
      before_total := ref_total;
      before_choice := choice_now;
      old_a := raw_a;
      old_b := raw_b;
      for z in vehicles'range loop
        left_a := false;
        left_b := false;
        if vehicles(z).present then
          move := moves(z);
          -- Kol sensörlerin arasında durur ve her iki taraftaki aracı da durdurur.
          if (z = 0 and entry_open = '0') or (z = 1 and exit_open = '0') then
            if (vehicles(z).front = 1 and move = 1) or (vehicles(z).front = 4 and move = -1) then
              move := 0;
            end if;
          end if;
          vehicles(z).front := maximum(C_BEFORE, minimum(C_AFTER, vehicles(z).front + move));
          left_b := vehicles(z).front = C_AFTER and move = 1;
          left_a := vehicles(z).front = C_BEFORE and move = -1;
          if left_a or left_b then
            vehicles(z).present := false;
            if left_b /= vehicles(z).from_a then aborted := aborted + 1; else passages := passages + 1; end if;
          end if;
        end if;
        p := pattern(vehicles(z));
        new_a(z) := p(1);
        new_b(z) := p(0);
        if not tracking then
          null;                                                -- sonuçlar testte elle yazılmıştır
        elsif left_b and vehicles(z).from_a then               -- tamamlanmış A'dan B'ye
          case natural'(z) is
            when 0      => ref_total := ref_total + 1;  entered := has_floor;
            when 1      => ref_total := ref_total - 1;
            when others => ref_floor(z - 2) := ref_floor(z - 2) + 1;
                           ref_booked(z - 2) := maximum(0, ref_booked(z - 2) - 1);
          end case;
        elsif left_a and not vehicles(z).from_a then           -- tamamlanmış B'den A'ya
          case natural'(z) is
            when 0      => ref_total := ref_total - 1;  ref_flags(4) := '1';
            when 1      => ref_total := ref_total + 1;  ref_flags(4) := '1';
            when others =>
              check(checks, ref_floor(z - 2) > 0, "IT-REF",
                    "scenario error: a vehicle leaves empty floor " & integer'image(z - 1));
              ref_floor(z - 2) := ref_floor(z - 2) - 1;
          end case;
        end if;
      end loop;
      if exceeded then ref_flags(3) := '1'; end if;
      if entered and G_RESERVATION then
        ref_booked(ref_assigned) := ref_booked(ref_assigned) + 1;
      end if;

      -- Atama: her araç için bir kez, araç A'da durduğunda ve yer olduğunda
      p := pattern(vehicles(0));
      if p = "00" then
        has_floor := false;
      elsif p = "10" and vehicles(0).from_a and not has_floor then
        if before_total < C_NOMINAL then
          ref_assigned := before_choice;
          has_floor := true;
        elsif ref_total < C_NOMINAL then
          ref_assigned := choice_now;
          has_floor := true;
        end if;
        if has_floor then
          ref_assigned_valid := true;
          admissions := admissions + 1;
        end if;
      end if;

      clear_reservations;

      if entry_clear /= (p = "00") then
        entry_clear    <= p = "00";
        occupied_since <= now;
      end if;
      if exit_clear /= (pattern(vehicles(1)) = "00") then
        exit_clear <= pattern(vehicles(1)) = "00";
        exit_since <= now;
      end if;

      for i in 1 to 2 loop                                     -- kontak sıçraması
        raw_a <= new_a;
        raw_b <= new_b;
        wait for 310 us;
        raw_a <= old_a;
        raw_b <= old_b;
        wait for 170 us;
      end loop;
      raw_a <= new_a;
      raw_b <= new_b;
      wait for C_STEP - 960 us;

      steps := steps + 1;
      if tracking then
        compare_outputs;
        compare_gates;
      end if;
      moves := (others => 0);
    end procedure step;

    ------------------------------------------------------------------ senaryo yardımcıları
    procedure idle(count : positive) is
    begin
      for i in 1 to count loop step; end loop;
    end procedure idle;

    procedure arrive(zone : natural; from_a : boolean := true) is
    begin
      vehicles(zone).present := true;
      vehicles(zone).from_a  := from_a;
      if from_a then vehicles(zone).front := C_BEFORE; else vehicles(zone).front := C_AFTER; end if;
    end procedure arrive;

    -- Diğerleri dururken bir aracı belirli sayıda birim hareket ettirir.
    procedure advance(zone : natural; distance : integer) is
    begin
      for i in 1 to abs distance loop
        if distance > 0 then moves(zone) := 1; else moves(zone) := -1; end if;
        step;
      end loop;
    end procedure advance;

    type t_kind is (NONE, FORWARD, BACKWARD);
    type t_kinds is array (0 to C_ZONES - 1) of t_kind;
    constant C_NOBODY : t_kinds := (others => NONE);
    variable kinds : t_kinds := (others => NONE);

    -- Seçilen bütün bölgelerde geçişleri aynı anda tamamlar.
    procedure pass_together is
    begin
      for z in kinds'range loop
        if kinds(z) /= NONE then arrive(z, kinds(z) = FORWARD); end if;
      end loop;
      for i in 1 to C_AFTER - C_BEFORE loop
        for z in kinds'range loop
          case kinds(z) is
            when FORWARD  => moves(z) := 1;
            when BACKWARD => moves(z) := -1;
            when NONE     => null;
          end case;
        end loop;
        step;
      end loop;
      for z in kinds'range loop
        if kinds(z) /= NONE then
          check(checks, not vehicles(z).present, "IT-REF",
                "the vehicle could pass, zone " & integer'image(z));
        end if;
      end loop;
      kinds := C_NOBODY;
    end procedure pass_together;

    procedure pass(zone : natural; kind : t_kind := FORWARD) is
    begin
      kinds(zone) := kind;
      pass_together;
    end procedure pass;

    procedure park(floor_index : natural) is
    begin
      pass(2 + floor_index);
    end procedure park;

    procedure clear_reference is
    begin
      ref_total := 0;
      ref_floor := (others => 0);
      ref_booked := (others => 0);
      ref_flags := (others => '0');
      ref_assigned := 0;
      ref_assigned_valid := false;
      has_floor := false;
    end procedure clear_reference;

    procedure restart is
    begin
      vehicles  := (others => (false, true, -1));
      emergency <= '0';
      alarm_ack <= '0';
      raw_a     <= (others => '0');
      raw_b     <= (others => '0');
      rst       <= '1';
      clear_reference;
      tracking := false;
      step;
      rst <= '0';
      step;
      tracking := true;
      entry_was_open := true;
      exit_was_open  := true;
      entry_idle := 0;
      exit_idle  := 0;
    end procedure restart;

    procedure close_gates is                       -- iki kol da inene kadar bekle
    begin
      idle(8);
      check(checks, entry_open = '0' and exit_open = '0', "IT-GATE", "both gates closed");
    end procedure close_gates;

    procedure acknowledge is
    begin
      alarm_ack <= '1';
      wait for 4 * C_PERIOD;
      alarm_ack <= '0';
      wait for 4 * C_PERIOD;
      ref_flags := (others => '0');
      if exceeded then ref_flags(3) := '1'; end if;
    end procedure acknowledge;

    procedure set_emergency(value : std_logic) is
    begin
      emergency <= value;
      wait for 4 * C_PERIOD;
    end procedure set_emergency;

    -- Garajı doldurur; her araç bir sonrakinden önce atanan kata park eder.
    procedure fill(target : natural; one_by_one : boolean := true) is
    begin
      if one_by_one then
        while ref_total < target loop
          pass(0);
          park(ref_assigned);
        end loop;
      else                                          -- büyük garajlar: aynı anda çok araç
        while ref_total < target loop
          pass(0);
        end loop;
        while floor_sum < ref_total loop
          for n in 0 to G_FLOORS - 1 loop
            if ref_floor(n) < G_CAPACITY and floor_sum + n < ref_total then
              kinds(2 + n) := FORWARD;
            end if;
          end loop;
          pass_together;
        end loop;
      end if;
    end procedure fill;

    procedure start_phase(value : t_phase) is
    begin
      phase <= value;
      report "EVIDENCE " & t_phase'image(value) & " starts at " & time'image(now);
    end procedure start_phase;

    -- Elle yazılmış sonuçlar, referans modelden bağımsız
    procedure expect(id : string; totals, ramps : natural; fault : std_logic_vector(5 downto 0);
                     message : string) is
    begin
      check(checks, to_integer(total) = totals, id, message & ": total "
            & integer'image(to_integer(total)));
      check(checks, to_integer(transit) = ramps, id, message & ": transit "
            & integer'image(to_integer(transit)));
      check(checks, flags = fault, id, message & ": flags " & to_string(flags));
    end procedure expect;

    -- Bozuk sensörler için doğrudan sensör sürme; referans model duraklatılır.
    procedure drive(zone : natural; value : std_logic_vector(1 downto 0); count : positive := 1) is
    begin
      raw_a(zone) <= value(1);
      raw_b(zone) <= value(0);
      for i in 1 to count loop
        wait for C_STEP;
      end loop;
    end procedure drive;

    variable changes, old_changes : natural;
    variable r : real;
    variable choice : natural;
    type t_patience is array (0 to C_ZONES - 1) of natural;
    variable patience : t_patience := (others => 0);
    variable start_passages, start_aborted, start_admissions : natural;
    variable on_ramp, highest : natural := 0;
    variable moving_in, moving_out : integer;
    variable old_assigned : natural;
    constant C_THREE_BY_TEN : boolean := G_FLOORS = 3 and G_CAPACITY = 10;
    constant C_SMALL        : boolean := C_NOMINAL <= 100;
  begin
    wait for 3 * C_PERIOD + 130 us;                -- hiçbir zaman clock ile hizalı değil
    restart;

    if G_DIRECTED then
      -------------------------------------------------------------- IT-01
      start_phase(PH_IT01);
      expect("IT-01", 0, 0, "000000", "after reset");
      check(checks, assigned_valid = '0' and full = '0' and level = "00", "IT-01", "reset outputs");
      close_gates;
      arrive(0);
      advance(0, 1);
      check(checks, entry_open = '1' and assigned_valid = '1' and assigned = 0, "IT-01",
            "opens and assigns floor 1");
      advance(0, 5);
      expect("IT-01", 0, 0, "000000", "not counted before the zone is clear");
      advance(0, 1);          expect("IT-01", 1, 1, "000000", "entered, on the ramp");
      park(0);                expect("IT-01", 1, 0, "000000", "parked on floor 1");
      check(checks, floor_value(0) = 1, "IT-01", "floor 1 holds it");
      close_gates;
      pass(2, BACKWARD);      expect("IT-01", 1, 1, "000000", "left floor 1");
      check(checks, floor_value(0) = 0, "IT-01", "floor 1 is empty");
      arrive(1);
      advance(1, 1);
      check(checks, exit_open = '1' and entry_open = '0', "IT-01", "only the exit opens");
      advance(1, 6);          expect("IT-01", 0, 0, "000000", "vehicle has left");
      close_gates;

      -------------------------------------------------------------- IT-02
      start_phase(PH_IT02);
      if C_THREE_BY_TEN then
        fill(14);  check(checks, level = "00" and percent = 46, "IT-02", "14 vehicles: 46 %");
        for n in 0 to 2 loop                       -- atamalar 1, 2, 3, 1, 2, 3, ... sırasıyla gitti
          check(checks, floor_value(n) = 5 - n / 2, "IT-02", "evenly filled");
        end loop;
        fill(15);  check(checks, level = "01" and percent = 50, "IT-02", "15 vehicles: 50 %");
        fill(23);  check(checks, level = "01" and percent = 76, "IT-02", "23 vehicles: 76 %");
        fill(24);  check(checks, level = "10" and percent = 80, "IT-02", "24 vehicles: 80 %");
        fill(29);  check(checks, level = "10" and percent = 96 and full = '0', "IT-02", "29 vehicles: 96 %");
      end if;
      fill(C_NOMINAL, C_SMALL);
      check(checks, level = "11" and percent = 100 and full = '1', "IT-02", "full");
      close_gates;
      old_assigned := to_integer(assigned);
      arrive(0);
      advance(0, 2);
      idle(40);                                    -- geçiş zaman aşımından daha uzun
      check(checks, entry_open = '0' and denied = '1', "IT-02", "refused, arm stays down");
      check(checks, assigned = old_assigned, "IT-02", "no new assignment when full");
      expect("IT-02", C_NOMINAL, 0, "000000", "waiting is not a fault");

      -------------------------------------------------------------- IT-03
      start_phase(PH_IT03);
      pass(2 + G_FLOORS - 1, BACKWARD);            -- en üst kattan ayrılır
      check(checks, entry_open = '0' and denied = '1', "IT-03", "still full while on the ramp");
      pass(1);
      check(checks, entry_open = '1' and denied = '0', "IT-03", "waiting vehicle admitted");
      check(checks, assigned = G_FLOORS - 1, "IT-03", "gets the floor that became free");
      advance(0, 5);
      expect("IT-03", C_NOMINAL, 1, "000000", "admitted vehicle entered");

      -- Hâlâ yukarıda olan bir kolda reddedildi (D-021)
      arrive(0);
      advance(0, 2);
      check(checks, entry_open = '1' and denied = '1', "IT-03", "arm up, sign refuses");
      park(G_FLOORS - 1);
      kinds(2) := BACKWARD;
      pass_together;
      pass(1);
      check(checks, denied = '0' and assigned = 0, "IT-03", "late assignment at the open arm");
      advance(0, 5);
      park(0);
      expect("IT-03", C_NOMINAL, 0, "000000", "full again");

      -------------------------------------------------------------- IT-04
      start_phase(PH_IT04);
      -- Dolu: iki kapı aynı clock'ta tamamlanır. Giren araç ışığa uymaz.
      pass(2, BACKWARD);
      changes := total_changes;
      kinds(0) := FORWARD;
      kinds(1) := FORWARD;
      set_emergency('1');
      pass_together;
      set_emergency('0');
      check(checks, total_changes = changes, "IT-04", "total never moved, also not for one clock");
      expect("IT-04", C_NOMINAL, 1, "000000", "entry and exit together when full");
      park(0);
      if C_NOMINAL > 1 then
        pass(2, BACKWARD);
        pass(1);
        pass(2 + G_FLOORS - 1, BACKWARD);
        changes := total_changes;
        kinds(0) := FORWARD;
        kinds(1) := FORWARD;
        pass_together;
        check(checks, total_changes = changes, "IT-04", "below capacity");
        expect("IT-04", C_NOMINAL - 1, 1, "000000", "entry and exit together below capacity");
      end if;
      restart;

      -------------------------------------------------------------- IT-05
      start_phase(PH_IT05);
      if C_NOMINAL > G_FLOORS then
        for i in 1 to G_FLOORS loop pass(0); end loop;
        changes     := floor_changes;
        old_changes := total_changes;
        kinds := (others => FORWARD);
        kinds(1) := NONE;
        pass_together;
        check(checks, floor_changes = changes + 1, "IT-05", "all floors change on one edge");
        check(checks, total_changes = old_changes + 1, "IT-05", "with the entry");
        expect("IT-05", G_FLOORS + 1, 1, "000000", "all floors and the entry together");
        changes := floor_changes;
        kinds := (others => BACKWARD);
        kinds(0) := NONE;
        kinds(1) := FORWARD;
        pass_together;
        check(checks, floor_changes = changes + 1, "IT-05", "all floors leave on one edge");
        expect("IT-05", G_FLOORS, G_FLOORS, "000000", "all floors and the exit together");
        if G_FLOORS > 1 then
          pass(3);
          changes := floor_changes;
          kinds(2) := FORWARD;
          kinds(3) := BACKWARD;
          pass_together;
          check(checks, floor_changes = changes + 1, "IT-05", "opposite directions on one edge");
          expect("IT-05", G_FLOORS, G_FLOORS - 1, "000000", "one arrives, one leaves");
        end if;
      end if;
      restart;

      -------------------------------------------------------------- IT-06
      start_phase(PH_IT06);
      for z in 0 to 2 loop                         -- giriş, çıkış ve 1. kat
        if z = 2 then pass(0); end if;             -- ilki tekrar ayrıldı
        for depth in 1 to 6 loop                   -- son sensöre kadar, sonra geri
          arrive(z);
          advance(z, depth);
          advance(z, -depth);
        end loop;
        arrive(z);                                 -- tereddüt eder, sonra tamamlar
        advance(z, 6);
        advance(z, -4);
        advance(z, 5);
      end loop;
      expect("IT-06", 1, 0, "000000", "only the completed passages count");
      restart;

      -------------------------------------------------------------- IT-07
      start_phase(PH_IT07);
      if G_FLOORS > 1 and C_NOMINAL > 2 then       -- üç araç, kapasite 1 iken de
        pass(0);
        park(1);                                   -- 1. kata yönlendirildi, 2. kata park ediyor
        check(checks, assigned = 0 and floor_value(0) = 0 and floor_value(1) = 1, "IT-07",
              "the real floor is counted");
        expect("IT-07", 1, 0, "000000", "not a fault");
        -- Araç bölgedeyken atama değişmez
        pass(0);
        arrive(0);
        advance(0, 4);
        -- Bir araç 2. katta, biri 1. kata gidiyor: gereksinimlerin kuralı 1. katı söyler.
        -- Rezervasyonlarla, varsa 3. kat daha boştur.
        choice := 0;
        if G_RESERVATION and G_FLOORS > 2 then choice := 2; end if;
        check(checks, assigned = choice, "IT-07", "assigned floor " & integer'image(choice + 1));
        park(0);                                   -- 1. kat artık en boş kat değil
        advance(0, -3);                            -- yalnızca A sensörüne geri
        idle(3);
        check(checks, assigned = choice, "IT-07", "no second assignment for the same vehicle");
        advance(0, 6);
        check(checks, assigned = choice, "IT-07", "kept until the vehicle is inside");
      end if;
      restart;

      -------------------------------------------------------------- IT-08
      start_phase(PH_IT08);
      if G_FLOORS > 1 then
        tracking := false;
        pass(0);
        close_gates;
        -- Aynı araç 1. katın rampasında durur, sonra tamamlar
        arrive(2);
        advance(2, 4);
        idle(40);
        check(checks, flags = "000010" and alarm = '1', "IT-08", "timeout on a floor ramp");
        advance(2, 3);
        check(checks, total = 1 and floor_value(0) = 1, "IT-08", "counted once after the timeout");
        -- Yine durur ve geri gider: olay yok
        pass(0);
        arrive(3);
        advance(3, 4);
        idle(40);
        advance(3, -4);
        check(checks, to_integer(transit) = 1, "IT-08", "not counted after a retreat");
        alarm_ack <= '1';
        wait for 4 * C_PERIOD;
        alarm_ack <= '0';
        wait for 4 * C_PERIOD;
        check(checks, flags = "000000" and alarm = '0', "IT-08", "acknowledged after the cause is gone");
        -- Hâlâ yukarıda olan bir kolda reddedildi: kol kapanamadığı için izlenir
        restart;
        fill(C_NOMINAL, C_SMALL);
        pass(2, BACKWARD);
        pass(1);
        pass(0);
        arrive(0);
        advance(0, 2);
        tracking := false;
        idle(40);
        check(checks, denied = '1' and entry_open = '1' and flags = "000010", "IT-08",
              "long refusal at the open arm raises TIMEOUT");
        restart;
        tracking := false;
        pass(0);
        park(0);
        pass(0);
        -- Giriş A sensörü aktif hâlde takılı: kapı açılır ve açık kalır
        close_gates;
        drive(0, "10", 40);
        check(checks, flags = "000010" and entry_open = '1', "IT-08", "stuck sensor: alarm, barrier open");
        alarm_ack <= '1';
        wait for 4 * C_PERIOD;
        check(checks, flags = "000010", "IT-08", "a present fault cannot be acknowledged");
        drive(0, "00", 8);
        alarm_ack <= '0';
        check(checks, flags = "000000" and entry_open = '0', "IT-08", "recovers when the sensor is repaired");
        expect("IT-08", 2, 1, "000000", "counts unchanged");
      end if;
      restart;

      -------------------------------------------------------------- IT-09
      start_phase(PH_IT09);
      tracking := false;
      pass(0);
      close_gates;
      drive(1, "11", 2);                           -- iki sensör aynı anda, kol aşağıda
      check(checks, flags = "000001" and alarm = '1', "IT-09", "sequence fault at the exit");
      drive(1, "01", 1);
      drive(1, "00", 2);
      expect("IT-09", 1, 1, "000001", "not counted");
      pass(1);
      expect("IT-09", 0, 0, "000001", "next vehicle is counted");
      alarm_ack <= '1';  wait for 4 * C_PERIOD;  alarm_ack <= '0';  wait for 4 * C_PERIOD;
      -- Giriş kolu inerken geçersiz değişim
      pass(0);
      wait until entry_open = '0' for 20 * C_STEP;
      drive(0, "11", 2);
      check(checks, entry_open = '1' and flags = "000001", "IT-09", "reopens on an invalid change while closing");
      drive(0, "00", 1);                           -- bir adımı atlar, yine olay yok
      expect("IT-09", 1, 1, "000001", "still one vehicle");
      restart;
      tracking := false;
      -- Bir clock'ta birkaç hata: iki bölgede sıra hatası ve girişte ters yön
      pass(0);
      arrive(0, from_a => false);
      advance(0, -6);
      raw_a(0) <= '0';                             -- ters yöndeki araç bölgeyi boşaltır
      raw_a(2) <= '1';  raw_b(2) <= '1';           -- iki imkânsız değişim
      raw_a(1) <= '1';  raw_b(1) <= '1';
      wait until alarm = '1' for C_STEP;
      wait for C_PERIOD / 4;
      check(checks, flags = "010001", "IT-09", "simultaneous faults appear on one edge, got " & to_string(flags));
      check(checks, total = 0, "IT-09", "the wrong-way passage is still counted");
      restart;

      -------------------------------------------------------------- IT-10
      start_phase(PH_IT10);
      fill(C_NOMINAL, C_SMALL);
      close_gates;
      arrive(0);
      advance(0, 2);                               -- reddedildi
      set_emergency('1');
      check(checks, entry_open = '1' and exit_open = '1', "IT-10", "opens while refusing");
      advance(0, 5);                               -- içeri girer
      expect("IT-10", C_NOMINAL + 1, 1, "001000", "31st vehicle is counted");
      pass(0);
      expect("IT-10", C_NOMINAL + 2, 2, "001000", "32nd vehicle is counted");
      idle(10);
      arrive(0);
      advance(0, 4);                               -- kolun altında araç varken serbest bırakıldı
      set_emergency('0');
      idle(10);
      check(checks, entry_open = '1' and exit_open = '0', "IT-10", "entry waits for its vehicle");
      advance(0, -4);                              -- geri çıkar
      close_gates;
      arrive(0);
      advance(0, 2);
      check(checks, denied = '1' and entry_open = '0', "IT-10", "refused above capacity");
      pass(1);
      pass(1);
      acknowledge;
      expect("IT-10", C_NOMINAL, 0, "000000", "exact again after two exits");
      check(checks, denied = '1', "IT-10", "still full");
      pass(2, BACKWARD);
      pass(1);
      check(checks, denied = '0' and entry_open = '1', "IT-10", "normal admission again");
      advance(0, 5);
      expect("IT-10", C_NOMINAL, 1, "000000", "back to nominal");
      restart;

      -------------------------------------------------------------- IT-11
      start_phase(PH_IT11);
      pass(0);
      set_emergency('1');
      pass(0, BACKWARD);      expect("IT-11", 0, 0, "010000", "out through the entry");
      acknowledge;
      pass(1, BACKWARD);      expect("IT-11", 1, 1, "010000", "in through the exit");
      changes := total_changes;
      kinds(0) := BACKWARD;
      kinds(1) := BACKWARD;
      pass_together;          expect("IT-11", 1, 1, "010000", "both wrong way, opposite effect");
      check(checks, total_changes = changes, "IT-11", "applied on one edge");
      if C_TOTAL_MAX >= 3 then
        changes := total_changes;
        kinds(0) := FORWARD;
        kinds(1) := BACKWARD;
        pass_together;
        check(checks, total = 3 and total_changes = changes + 1, "IT-11", "two arrivals on one edge");
        kinds(0) := BACKWARD;
        kinds(1) := FORWARD;
        pass_together;
        check(checks, total = 1 and total_changes = changes + 2, "IT-11", "two departures on one edge");
      end if;
      set_emergency('0');
      restart;

      -------------------------------------------------------------- IT-12
      start_phase(PH_IT12);
      pass(0);
      for z in 0 to 2 loop                         -- giriş, çıkış ve 1. kat
        for depth in 1 to 5 loop                   -- A'da, ikisinde de ve B'de yakalandı
          if z = 1 then set_emergency('1'); end if;  -- aracın çıkış kolunu geçmesine izin verir
          arrive(z);
          advance(z, depth);
          tracking := false;
          rst <= '1';
          wait for 3 * C_PERIOD;
          check(checks, entry_open = '1' and exit_open = '1' and total = 0 and flags = "000000",
                "IT-12", "reset state");
          rst <= '0';
          wait for 3 * C_PERIOD;
          clear_reference;
          idle(4);
          if z < 2 then
            check(checks, (z = 0 and entry_open = '1') or (z = 1 and exit_open = '1'), "IT-12",
                  "stays open on the caught vehicle");
          end if;
          advance(z, 7 - depth);
          expect("IT-12", 0, 0, "000000", "caught vehicle is not counted");
          set_emergency('0');
          clear_reference;
          tracking := true;
          entry_idle := 0;
          exit_idle  := 0;
          pass(0);
          expect("IT-12", 1, 1, "000000", "next vehicle is counted");
        end loop;
      end loop;
      restart;

      -------------------------------------------------------------- IT-13
      start_phase(PH_IT13);
      tracking := false;
      close_gates;
      drive(0, "01", 2);                           -- A ölü: araç yalnızca B'de görülür
      check(checks, entry_open = '0' and flags = "000000", "IT-13", "dead sensor A: arm stays down, no alarm");
      drive(0, "00", 2);
      drive(0, "10", 2);                           -- B ölü: vazgeçilmiş bir yaklaşma gibi görünür
      drive(0, "00", 2);
      expect("IT-13", 0, 0, "000000", "dead sensor B: vehicle missed, no alarm");
      park(0);
      expect("IT-13", 0, 0, "100100", "found when the missed vehicle reaches a floor");
      check(checks, count_valid = '0', "IT-13", "integrity lost");
      if C_NOMINAL = 1 then                        -- toplam yer var diyor, ama tek kat dolu
        drive(0, "10", 10);
        check(checks, denied = '1' and entry_open = '0' and full = '0', "IT-13", "no floor available");
      end if;
      restart;

      -------------------------------------------------------------- IT-15
      start_phase(PH_IT15);
      tracking := false;
      pass(1);
      expect("IT-15", 0, 0, "000100", "exit from an empty garage");
      check(checks, count_valid = '0' and alarm = '1', "IT-15", "underflow clears count_valid");
      pass(0);
      pass(1);
      alarm_ack <= '1';  wait for 4 * C_PERIOD;  alarm_ack <= '0';  wait for 4 * C_PERIOD;
      check(checks, count_valid = '0' and flags = "000100", "IT-15", "not restored by traffic or acknowledge");
      restart;
      check(checks, count_valid = '1' and flags = "000000", "IT-15", "restored by reset");
      if C_TOTAL_MAX <= 300 then
        set_emergency('1');
        while ref_total < C_TOTAL_MAX loop pass(0); end loop;
        expect("IT-15", C_TOTAL_MAX, C_TOTAL_MAX, "001000", "largest exact count");
        changes := total_changes;
        kinds(0) := FORWARD;
        kinds(1) := FORWARD;
        pass_together;
        check(checks, count_valid = '1' and total_changes = changes, "IT-15", "entry and exit at the maximum");
        tracking := false;
        pass(0);
        expect("IT-15", C_TOTAL_MAX, C_TOTAL_MAX, "001100", "one more cannot be stored");
        check(checks, count_valid = '0', "IT-15", "overflow clears count_valid");
      end if;
      restart;

      -------------------------------------------------------------- IT-16
      -- Acil durum ve her bağıl zamanda gelen araçlar (D-020). Atama her araç için
      -- kurala uymalıdır; bunu compare_outputs denetler.
      start_phase(PH_IT16);
      if G_FLOORS > 1 and C_NOMINAL > 12 then
        for offset in -6 to 8 loop                 -- gelişe göre acil durum zamanı
          close_gates;
          tracking := false;
          old_assigned := to_integer(assigned);
          if offset < 0 then
            emergency <= '1';
            wait for (-offset) * 1 ms;
          end if;
          raw_a(0) <= '1';
          if offset >= 0 then
            wait for offset * 1 ms;
            emergency <= '1';
          end if;
          wait for 12 ms;
          choice := choice_now;
          check(checks, assigned = choice and assigned_valid = '1' and entry_open = '1', "IT-16",
                "emergency from closed, offset " & integer'image(offset));
          emergency <= '0';
          arrive(0);
          vehicles(0).front  := 0;
          ref_assigned       := choice;
          ref_assigned_valid := true;
          has_floor          := true;
          wait for 12 ms;
          entry_was_open := true;
          exit_was_open  := exit_open = '1';
          entry_idle     := 0;
          exit_idle      := 0;
          tracking       := true;
          advance(0, 6);
          park(choice);                            -- sonraki araç başka bir kata ihtiyaç duyar
          if ref_total = C_NOMINAL then
            pass(2, BACKWARD);
            pass(1);
          end if;
        end loop;
        -- Serbest bırakmadan hemen sonra, kapanmanın her evresinde gelen bir araç
        for offset in 0 to 6 loop
          close_gates;
          set_emergency('1');
          idle(2);
          set_emergency('0');
          if offset > 0 then idle(offset); end if;
          arrive(0);
          advance(0, 2);
          check(checks, entry_open = '1' and denied = '0', "IT-16", "arrival after the release");
          advance(0, 5);
          park(ref_assigned);
          if ref_total = C_NOMINAL then
            pass(2, BACKWARD);
            pass(1);
          end if;
        end loop;
        -- Açık, bekleme ve kapanma durumlarında, iki kapıda da acil durum
        for offset in 0 to 6 loop
          if ref_total = floor_sum then pass(2 + occupied_floor, BACKWARD); end if;
          kinds(0) := FORWARD;
          kinds(1) := FORWARD;
          pass_together;
          if offset > 0 then idle(offset); end if;
          set_emergency('1');
          check(checks, entry_open = '1' and exit_open = '1', "IT-16", "opens in every gate state");
          idle(8);
          set_emergency('0');
          close_gates;
        end loop;
      end if;
      restart;

      -------------------------------------------------------------- IT-17
      -- Yeniden açılma: araçlar bekleme ve kapanmanın her evresinde, iki kapıda da gelir.
      start_phase(PH_IT17);
      for i in 1 to minimum(3, C_NOMINAL) loop pass(0); end loop;
      for offset in 1 to 7 loop
        pass(1, FORWARD);
        idle(offset);
        arrive(1);
        advance(1, 2);
        check(checks, exit_open = '1', "IT-17", "exit reopens");
        advance(1, -2);
        pass(0);
        idle(offset);
        if ref_total < C_NOMINAL then
          arrive(0);
          advance(0, 2);
          check(checks, entry_open = '1', "IT-17", "entry reopens");
          advance(0, -2);
        end if;
      end loop;
      restart;

      -------------------------------------------------------------- IT-18
      -- İki kapıdaki duraklamalar ve retler diğer kapıyı etkilemez.
      start_phase(PH_IT18);
      fill(C_NOMINAL, C_SMALL);
      close_gates;
      arrive(0);
      advance(0, 2);
      pass(2 + G_FLOORS - 1, BACKWARD);
      arrive(1);
      advance(1, 6);                               -- giriş reddederken ayrılır
      check(checks, exit_open = '1' and entry_open = '0' and denied = '1', "IT-18",
            "exit works while the entry refuses");
      advance(1, 1);
      check(checks, denied = '0' and entry_open = '1', "IT-18", "entry reacts to the free place");
      advance(0, 5);
      expect("IT-18", C_NOMINAL, 1, "000000", "full again");
      restart;
    end if;

    ---------------------------------------------------------------- IT-14
    if G_RANDOM_STEPS > 0 then
      start_phase(PH_IT14);
      start_passages   := passages;
      start_aborted    := aborted;
      start_admissions := admissions;
      for i in 1 to G_RANDOM_STEPS loop
        on_ramp    := ref_total - floor_sum;
        moving_in  := 0;                           -- rampalardaki araçlar, bir bölgede zaten meşgul
        for z in vehicles'range loop
          if vehicles(z).present and ((z = 0 and not vehicles(z).from_a) or (z = 1 and vehicles(z).from_a)
                                      or (z >= 2 and vehicles(z).from_a)) then
            moving_in := moving_in + 1;
          end if;
        end loop;
        moving_out := on_ramp - moving_in;         -- rampalardaki serbest araçlar
        for z in vehicles'range loop
          uniform(seed1, seed2, r);
          if not vehicles(z).present then
            patience(z) := 0;
            case natural'(z) is
              when 0 =>
                -- Uzun dalgalar: garaj dolar ve boşalır
                if (r < 0.45 and (i / 3000) mod 2 = 0) or r < 0.08 then
                  arrive(0);
                elsif r > 0.985 and moving_out > 0 and entry_open = '1' then
                  arrive(0, from_a => false);  moving_out := moving_out - 1;
                end if;
              when 1 =>
                if r < 0.30 and moving_out > 0 and ((i / 3000) mod 2 = 1 or r < 0.10) then
                  arrive(1);  moving_out := moving_out - 1;
                elsif r > 0.985 and exit_open = '1' and ref_total < C_TOTAL_MAX - 3 then
                  arrive(1, from_a => false);
                end if;
              when others =>
                if r < 0.25 and moving_out > 0 and ref_floor(z - 2) < 2 ** C_FLOOR_W - 2
                   and (z - 2 = ref_assigned or r < 0.05 or ref_floor(z - 2) < G_CAPACITY) then
                  arrive(z);  moving_out := moving_out - 1;
                elsif ref_floor(z - 2) > 0 and ((r > 0.80 and (i / 3000) mod 2 = 1) or r > 0.98) then
                  arrive(z, from_a => false);
                end if;
            end case;
          end if;
          if vehicles(z).present then
            uniform(seed1, seed2, r);
            patience(z) := patience(z) + 1;
            if r < 0.80 or (patience(z) > 10 and r < 0.9) then
              moves(z) := 1;
            elsif r < 0.92 then
              moves(z) := 0;
            else
              moves(z) := -1;
            end if;
            if not vehicles(z).from_a then moves(z) := -moves(z); end if;
            -- Reddedilen sürücü kapalı bir kolda bekler; açık bir kolda ayrılır ya da içeri girer.
            if z = 0 and vehicles(0).from_a and not has_floor then
              if vehicles(0).front = 1 and emergency = '0' then
                if r < 0.03 then moves(0) := -1; elsif r > 0.97 then moves(0) := 1; else moves(0) := 0; end if;
              end if;
              if vehicles(0).front <= 1 and entry_open = '1' and patience(0) > 15 then
                moves(0) := -1;
              end if;
            end if;
            if z = 0 and ref_total >= C_TOTAL_MAX - 2 and vehicles(0).from_a then moves(0) := -1; end if;
          end if;
        end loop;
        uniform(seed1, seed2, r);
        if emergency = '0' and r < 0.002 then
          set_emergency('1');
        elsif emergency = '1' and r < 0.03 then
          set_emergency('0');
        elsif r > 0.995 then
          acknowledge;
        end if;
        step;
        highest := maximum(highest, ref_total);
      end loop;
      report "RANDOM seed " & integer'image(G_SEED) & ": " & integer'image(G_RANDOM_STEPS) & " steps, "
        & integer'image(passages - start_passages) & " completed passages, "
        & integer'image(aborted - start_aborted) & " aborted, "
        & integer'image(admissions - start_admissions) & " assignments, highest total "
        & integer'image(highest);
      check(checks, passages - start_passages > G_RANDOM_STEPS / 50, "IT-14", "traffic was generated");
    end if;

    check(checks, not G_FORCE_FAIL, "FORCED", "intentional failure");
    report_pass("tb_parkcore_top", checks);
    stop;
    wait;
  end process p_main;
end architecture sim;
