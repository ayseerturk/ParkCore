-- UT-RES: G_RESERVATION_EN = true ile floor_allocator (D-034).
-- Testbench sistemin geri kalanını oynar: araçları giriş, rampalar ve katlar arasında
-- hareket ettirir ve bütün girişleri bunlardan türetir. Her olaydan sonra seçim, aracı geri
-- dönen bir kabulle yoklanır ve kuralın tanımıyla karşılaştırılır: kapasitenin altındaki
-- katlar arasında "sayı + rezervasyon" değeri en düşük olan, eşitlikte küçük numaralı kat.
-- UT-RES-01 ile 11 arasının sonuçları elle yazılmıştır, UT-RES-12 rastgele trafiktir.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library std;
use std.env.all;

use work.parkcore_pkg.all;
use work.tb_support_pkg.all;

entity tb_floor_reservation is
  generic (
    G_FLOORS     : integer  := 3;
    G_CAPACITY   : integer  := 10;
    G_SEED       : positive := 1;
    G_STEPS      : natural  := 6000;
    G_FORCE_FAIL : boolean  := false
  );
end entity tb_floor_reservation;

architecture sim of tb_floor_reservation is
  constant C_PERIOD  : time     := 10 ns;
  constant C_FLOOR_W : positive := floor_count_width(G_CAPACITY);
  constant C_NOMINAL : positive := G_FLOORS * G_CAPACITY;
  constant C_MAX     : positive := 2 ** C_FLOOR_W - 1;

  type t_phase is (PH_START, PH_CREATE, PH_TURN_BACK, PH_UNASSIGNED, PH_OTHER_FLOOR, PH_NEARLY_FULL,
                   PH_NO_FLOOR_VISIT, PH_OVERBOOKED, PH_SAME_CLOCK, PH_RESET, PH_BOUNDS, PH_WAITING,
                   PH_RANDOM);
  signal phase : t_phase := PH_START;

  signal clk          : std_logic := '0';
  signal rst          : std_logic := '1';
  signal admit        : std_logic := '0';
  signal counts       : unsigned(G_FLOORS * C_FLOOR_W - 1 downto 0) := (others => '0');
  signal entry_clear  : std_logic := '1';
  signal entry_passed : std_logic := '0';
  signal floor_passed : std_logic_vector(G_FLOORS - 1 downto 0) := (others => '0');
  signal ramps_empty  : std_logic := '1';
  signal has_space    : std_logic := '1';
  signal available    : std_logic;
  signal assigned     : unsigned(floor_index_width(G_FLOORS) - 1 downto 0);
  signal valid        : std_logic;
begin
  clk <= not clk after C_PERIOD / 2;

  dut : entity work.floor_allocator
    generic map (G_FLOORS => G_FLOORS, G_FLOOR_CAPACITY => G_CAPACITY, G_RESERVATION_EN => true)
    port map (clk => clk, rst => rst, admit => admit, floor_counts => counts,
              entry_clear => entry_clear, entry_passed => entry_passed,
              floor_passed => floor_passed, ramps_empty => ramps_empty, has_space => has_space,
              floor_available => available, assigned_floor => assigned, assigned_valid => valid);

  p_main : process
    variable checks : natural := 0;
    variable seed1, seed2 : positive := G_SEED;
    variable r : real;

    type t_list is array (0 to G_FLOORS - 1) of integer;
    type t_flags is array (0 to G_FLOORS - 1) of boolean;
    constant C_NONE : t_flags := (others => false);

    variable on_floor : t_list := (others => 0);
    variable booked   : t_list := (others => 0);   -- kurala göre rezervasyonlar
    variable transit  : integer := 0;
    variable clears, clears_at_use, creations, saturated : natural := 0;
    variable force_no_space : boolean := false;    -- yalnızca sayaç sınırı için

    impure function total return integer is
      variable sum : integer := transit;
    begin
      for n in on_floor'range loop sum := sum + on_floor(n); end loop;
      return sum;
    end function total;

    impure function any_free return boolean is
    begin
      for n in on_floor'range loop
        if on_floor(n) < G_CAPACITY then return true; end if;
      end loop;
      return false;
    end function any_free;

    impure function space return boolean is
    begin
      return any_free and total < C_NOMINAL and not force_no_space;
    end function space;

    impure function no_floor_left return boolean is
    begin
      for n in on_floor'range loop
        if on_floor(n) + booked(n) < G_CAPACITY and on_floor(n) < G_CAPACITY then return false; end if;
      end loop;
      return true;
    end function no_floor_left;

    procedure show is                              -- occupancy_manager ve üst seviyenin çıkışları
    begin
      for n in on_floor'range loop
        counts((n + 1) * C_FLOOR_W - 1 downto n * C_FLOOR_W) <= to_unsigned(on_floor(n), C_FLOOR_W);
      end loop;
      if transit = 0 then ramps_empty <= '1'; else ramps_empty <= '0'; end if;
      if space then has_space <= '1'; else has_space <= '0'; end if;
    end procedure show;

    procedure clocks(n : positive) is
    begin
      for i in 1 to n loop wait until rising_edge(clk); end loop;
      wait for C_PERIOD / 4;
    end procedure clocks;

    -- Bütün olaylar aynı clock'ta olur. inside: kabul edilen araç içeri girdi;
    -- arrive, leave: kat başına bir araç; gone: bir araç garajdan ayrılır.
    procedure events(inside : boolean; arrive, leave : t_flags; gone : boolean := false;
                     has_assignment : boolean := true) is
      variable dest : natural;
    begin
      dest := to_integer(assigned);
      if inside then entry_passed <= '1';  entry_clear <= '1'; end if;
      for n in arrive'range loop
        if arrive(n) then floor_passed(n) <= '1'; end if;
      end loop;
      wait until rising_edge(clk);
      for n in arrive'range loop
        if arrive(n) then
          on_floor(n) := on_floor(n) + 1;
          transit := transit - 1;
          if booked(n) > 0 then booked(n) := booked(n) - 1; end if;
        elsif leave(n) then
          on_floor(n) := on_floor(n) - 1;
          transit := transit + 1;
        end if;
      end loop;
      if inside then
        transit := transit + 1;
        if has_assignment then
          creations := creations + 1;
          if booked(dest) < C_MAX then booked(dest) := booked(dest) + 1; else saturated := saturated + 1; end if;
        end if;
      end if;
      if gone then transit := transit - 1; end if;
      show;                                        -- sayaçlar bu kenardan sonra değişir
      entry_passed <= '0';
      floor_passed <= (others => '0');
      if transit = 0 or (no_floor_left and space) then
        for n in booked'range loop
          if booked(n) > 0 then
            if transit /= 0 then clears_at_use := clears_at_use + 1; end if;
            clears := clears + 1;
            exit;
          end if;
        end loop;
        booked := (others => 0);
      end if;
      clocks(5);
    end procedure events;

    -- Kabul: araç girişte duruyor; bir kat aldıysa true.
    procedure arrive_at_entry(message : string) is
      variable best : integer := -1;
    begin
      for n in on_floor'range loop
        if on_floor(n) < G_CAPACITY then
          if best < 0 then
            best := n;
          elsif on_floor(n) + booked(n) < on_floor(best) + booked(best) then
            best := n;
          end if;
        end if;
      end loop;
      check(checks, (available = '1') = (best >= 0), "UT-RES", message & ": available");
      entry_clear <= '0';
      admit       <= '1';
      wait until rising_edge(clk);
      admit <= '0';
      clocks(2);
      if best >= 0 then
        check(checks, assigned = best and valid = '1', "UT-RES", message & ": expected floor "
              & integer'image(best + 1) & ", got " & integer'image(to_integer(assigned) + 1));
      end if;
    end procedure arrive_at_entry;

    procedure turn_back is
    begin
      entry_clear <= '1';
      clocks(3);
    end procedure turn_back;

    procedure probe(message : string) is
    begin
      arrive_at_entry(message);
      turn_back;
    end procedure probe;

    procedure enter(message : string; floor : natural := 0) is    -- floor: elle yazılmış sonuç, 1 = en alt kat
    begin
      arrive_at_entry(message);
      if floor > 0 then
        check(checks, assigned = floor - 1, "UT-RES", message & ": written result floor " & integer'image(floor));
      end if;
      events(true, C_NONE, C_NONE);
    end procedure enter;

    procedure one(floor : positive; arriving : boolean) is
      variable f : t_flags := C_NONE;
    begin
      f(floor - 1) := true;
      if arriving then events(false, f, C_NONE); else events(false, C_NONE, f); end if;
    end procedure one;

    procedure park(floor : positive) is begin one(floor, true); end procedure park;
    procedure depart(floor : positive) is begin one(floor, false); end procedure depart;
    procedure leave_garage is begin events(false, C_NONE, C_NONE, gone => true); end procedure leave_garage;

    procedure restart is
    begin
      rst <= '1';
      on_floor := (others => 0);  booked := (others => 0);  transit := 0;
      force_no_space := false;
      entry_clear <= '1';
      show;
      clocks(2);
      rst <= '0';
      clocks(3);
    end procedure restart;

    -- Rampalarda araçlar varken sabit sayılar, rezervasyon yok
    procedure set_counts(values : t_list; ramps : natural) is
    begin
      restart;
      on_floor := values;  transit := ramps;
      show;
      clocks(5);
    end procedure set_counts;

    procedure start_phase(value : t_phase) is
    begin
      phase <= value;
      report "EVIDENCE " & t_phase'image(value) & " starts at " & time'image(now);
    end procedure start_phase;

    procedure expect(floor : positive; message : string) is
    begin
      arrive_at_entry(message);
      check(checks, assigned = floor - 1, "UT-RES", message & ": written result floor " & integer'image(floor)
            & ", got " & integer'image(to_integer(assigned) + 1));
      turn_back;
    end procedure expect;

    variable arriving, leaving : t_flags;
    variable going_in, going_out : boolean;
    variable used : integer;
    variable compliance : real := 1.0;
    variable admissions, refusals : natural := 0;
  begin
    clocks(2);
    admit <= '1';  entry_clear <= '0';  clocks(1);  admit <= '0';  clocks(2);
    check(checks, valid = '0' and assigned = 0, "UT-RES", "reset dominates admit");
    restart;

    if G_FLOORS = 3 and G_CAPACITY = 10 then
      -------------------------------------------------- UT-RES-01: girişte oluşturulur, varışta bırakılır
      start_phase(PH_CREATE);
      enter("burst 1", 1);  enter("burst 2", 2);  enter("burst 3", 3);
      enter("burst 4, all equal again", 1);
      expect(2, "loads 2 1 1");
      park(2);  expect(2, "arrival keeps the load: 2 1 1");
      depart(2);  expect(2, "departure lowers it: 2 0 1");

      -------------------------------------------------- UT-RES-02: geri dönmek hiçbir şey bırakmaz
      start_phase(PH_TURN_BACK);
      restart;
      transit := 1;  show;  clocks(5);             -- başka bir araç rampaları meşgul tutar
      for i in 1 to 5 loop expect(1, "vehicle turned back"); end loop;

      -------------------------------------------------- UT-RES-03: atama olmadan girdi
      start_phase(PH_UNASSIGNED);
      set_counts((4, 4, 4), 1);
      enter("load 5 4 4", 1);
      entry_clear <= '0';  clocks(3);              -- ışığa rağmen içeri girer
      events(true, C_NONE, C_NONE, has_assignment => false);
      expect(2, "no reservation for the old assignment");
      expect(2, "admitted, turns back");
      entry_clear <= '0';  clocks(3);              -- sonraki de ışığa rağmen içeri girer
      events(true, C_NONE, C_NONE, has_assignment => false);
      expect(2, "the assignment of the first one is not used");

      -------------------------------------------------- UT-RES-04: sürücü başka bir kat kullanır
      start_phase(PH_OTHER_FLOOR);
      set_counts((0, 0, 0), 1);
      enter("sent to 1", 1);
      park(3);                                     -- 3'ü kullanır: yükler 1 0 1, biri eskimiş
      expect(2, "stale reservation on 1");
      enter("sent to 2", 2);  park(2);             -- rezervasyonsuz bir araç kalır
      expect(1, "lowest load, tie 1 1 1");
      leave_garage;                                -- rampalar boş
      expect(1, "stale reservation gone: 0 1 1");

      -------------------------------------------------- UT-RES-05: neredeyse dolu ve dolu katlar
      start_phase(PH_NEARLY_FULL);
      set_counts((9, 10, 8), 1);
      expect(3, "9 10 8");
      enter("last but one", 3);
      enter("tie of 1 and 3", 1);
      check(checks, total = 30, "UT-RES", "garage full with three on the ramps");
      park(1);  park(3);
      check(checks, available = '1', "UT-RES", "floor 3 keeps one place");
      depart(2);  leave_garage;
      expect(2, "loads 10 9 9, floor 1 full");
      set_counts((10, 10, 10), 0);
      check(checks, available = '0', "UT-RES", "all floors full");
      probe("nothing to assign");

      -------------------------------------------------- UT-RES-06: hiçbir kata uğramadan ayrılır
      start_phase(PH_NO_FLOOR_VISIT);
      set_counts((2, 2, 2), 1);
      enter("sent to 1", 1);
      leave_garage;                                -- buydu; kimse bilemez
      expect(2, "its reservation remains while the ramps are busy");
      leave_garage;
      expect(1, "and ends when they are empty");

      -------------------------------------------------- UT-RES-07: rezervasyonlar hiçbir kat bırakmıyor
      start_phase(PH_OVERBOOKED);
      set_counts((9, 10, 9), 1);
      enter("takes the place on 1", 1);            -- toplam 30
      leave_garage;                                -- yükler 10 10 9: fazla rezervasyon yok
      expect(3, "floor 3 is still free");
      enter("takes the place on 3", 3);
      leave_garage;                                -- yükler 10 10 10 ama toplam 29
      expect(1, "all cleared: 9 10 9");
      check(checks, clears_at_use > 0, "UT-RES", "recovered by the overbooking rule");

      -------------------------------------------------- UT-RES-08: bir clock'ta birkaç olay
      start_phase(PH_SAME_CLOCK);
      set_counts((5, 5, 5), 4);
      enter("sent to 1", 1);
      arrive_at_entry("sent to 2");
      events(true, (true, false, false), C_NONE);  -- 2'de oluşturuldu, 1'de bırakıldı
      expect(3, "loads 6 6 5");
      arrive_at_entry("sent to 3");
      events(true, (false, false, true), C_NONE);  -- 3'e rezervasyonsuz varış, bir tane oluşturuldu
      expect(1, "loads 6 6 7");
      arrive_at_entry("sent to 1");
      events(true, (true, false, false), C_NONE, gone => true);
      expect(2, "loads 8 6 7: created, nothing to release");
      events(false, (true, true, true), C_NONE);
      expect(2, "arrivals on all floors: 8 6 7");
      events(false, C_NONE, (true, true, true));
      expect(2, "departures from all floors: 7 5 6");

      -------------------------------------------------- UT-RES-09: reset
      start_phase(PH_RESET);
      set_counts((5, 6, 6), 2);
      enter("before the reset", 1);  enter("tie 6 6 6", 1);
      expect(2, "loads 7 6 6");
      rst <= '1';  clocks(1);                      -- yalnızca reset, girişler aynı kalır
      rst <= '0';
      booked := (others => 0);
      clocks(3);
      expect(1, "counts only: 5 6 6");
      restart;
      transit := 1;  show;  clocks(5);
      expect(1, "no reservation after reset");
      arrive_at_entry("admitted, then reset");
      rst <= '1';  clocks(1);  rst <= '0';  clocks(1);
      check(checks, valid = '0', "UT-RES", "reset clears the assignment");
      events(true, C_NONE, C_NONE, has_assignment => false);
      expect(1, "vehicle caught by the reset has no reservation");
    end if;

    ---------------------------------------------------- UT-RES-10: sayaçlar sınırlarında durur
    -- has_space sistemin kuralına aykırı olarak 0'da tutulur; aksi hâlde rezervasyonlar
    -- çok daha önce silinirdi.
    start_phase(PH_BOUNDS);
    set_counts((others => G_CAPACITY - 1), 1);
    force_no_space := true;
    show;
    saturated := 0;
    for i in 1 to G_FLOORS * C_MAX + 3 loop
      arrive_at_entry("towards the limit");
      events(true, C_NONE, C_NONE);
    end loop;
    check(checks, saturated = 3, "UT-RES", "three reservations above the limit");
    if G_FLOORS > 1 and G_CAPACITY > 1 then
      depart(2);                                   -- 2. kat artık bir farkla en düşük
      expect(2, "floor 1 stays at the limit, no wrap");
    end if;
    force_no_space := false;
    show;
    booked := (others => 0);
    clocks(6);
    probe("recovered from the limit");

    ---------------------------------------------------- UT-RES-11: iki ayrılışın olduğu clock'ta kabul
    -- Garaj dolu, bir araç bekliyor. Bir araç en üst kattan, bir başkası garajdan aynı
    -- clock'ta ayrılır; bekleyen araç bir sonraki clock'ta kabul edilir.
    start_phase(PH_WAITING);
    if C_NOMINAL > G_FLOORS then
      set_counts((others => G_CAPACITY), 1);
      entry_clear <= '0';
      clocks(1);
      wait until rising_edge(clk);
      on_floor(G_FLOORS - 1) := G_CAPACITY - 1;
      show;                                        -- çıkış ve ayrılış: transit 1'de kalır
      admit <= '1';
      wait until rising_edge(clk);
      admit <= '0';
      clocks(2);
      check(checks, assigned = G_FLOORS - 1, "UT-RES", "gets the floor that became free on this clock");
      turn_back;
    end if;

    ---------------------------------------------------- UT-RES-12: rastgele trafik
    -- Bir clock'ta olay grupları; sürücüler ışığa değişen bir olasılıkla uyar.
    start_phase(PH_RANDOM);
    restart;
    clears_at_use := 0;
    for i in 1 to G_STEPS loop
      if i mod 500 = 1 then uniform(seed1, seed2, compliance); end if;
      arriving := C_NONE;  leaving := C_NONE;
      used := 0;
      for n in on_floor'range loop
        uniform(seed1, seed2, r);
        if r < 0.25 and used < transit and on_floor(n) < C_MAX and (booked(n) > 0 or r < 0.25 * (1.0 - compliance)) then
          arriving(n) := true;
          used := used + 1;
        elsif r > 0.90 and on_floor(n) > 0 then
          leaving(n) := true;
        end if;
      end loop;
      uniform(seed1, seed2, r);
      going_out := r < 0.3 and used < transit;
      uniform(seed1, seed2, r);
      going_in := r < 0.6 and space;
      if going_in then
        arrive_at_entry("random step " & integer'image(i));
        admissions := admissions + 1;
      end if;
      events(going_in, arriving, leaving, going_out);
      if not space then refusals := refusals + 1; end if;
      probe("random probe " & integer'image(i));
    end loop;
    report "RANDOM " & integer'image(admissions) & " admissions, " & integer'image(refusals)
      & " steps without space, " & integer'image(clears) & " clears, of these "
      & integer'image(clears_at_use) & " by the overbooking rule";
    check(checks, admissions > G_STEPS / 20, "UT-RES", "traffic was generated");

    check(checks, not G_FORCE_FAIL, "FORCED", "intentional failure");
    report_pass("tb_floor_reservation", checks);
    stop;
    wait;
  end process p_main;
end architecture sim;
