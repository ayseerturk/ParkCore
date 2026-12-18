-- UT-OCC: sonuçları elle yazılmış yönlendirilmiş sınır durumları, kritik toplamlarda
-- bütün kapı olayı kombinasyonları ve rastgele kurala uygun trafik.
-- Rastgele referans, bir araç topluluğudur (rampalarda, her katta); DUT'un güncelleme
-- kuralının bir kopyası değildir.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library std;
use std.env.all;

use work.parkcore_pkg.all;
use work.tb_support_pkg.all;

entity tb_occupancy_manager is
  generic (
    G_FLOORS     : integer  := 3;
    G_CAPACITY   : integer  := 10;
    G_SEED       : positive := 1;
    G_FORCE_FAIL : boolean  := false
  );
end entity tb_occupancy_manager;

architecture sim of tb_occupancy_manager is
  constant C_PERIOD    : time     := 10 ns;
  constant C_TOTAL_W   : positive := total_count_width(G_FLOORS, G_CAPACITY);
  constant C_FLOOR_W   : positive := floor_count_width(G_CAPACITY);
  constant C_NOMINAL   : positive := G_FLOORS * G_CAPACITY;
  constant C_TOTAL_MAX : positive := 2 ** C_TOTAL_W - 1;
  constant C_FLOOR_MAX : positive := 2 ** C_FLOOR_W - 1;
  constant C_NO_FLOOR  : std_logic_vector(G_FLOORS - 1 downto 0) := (others => '0');
  constant C_ALL       : std_logic_vector(G_FLOORS - 1 downto 0) := (others => '1');

  type t_phase is (PH_START, PH_ENTRY_EXIT, PH_FLOORS, PH_OVER_CAPACITY, PH_COMBINATIONS,
                   PH_LIMITS, PH_EXTREMES, PH_RANDOM);
  signal phase : t_phase := PH_START;

  signal clk : std_logic := '0';
  signal rst : std_logic := '1';
  signal entry_ab, entry_ba, exit_ab, exit_ba : std_logic := '0';
  signal floor_ab, floor_ba : std_logic_vector(G_FLOORS - 1 downto 0) := (others => '0');
  signal total, transit : unsigned(C_TOTAL_W - 1 downto 0);
  signal floors         : unsigned(G_FLOORS * C_FLOOR_W - 1 downto 0);
  signal count_valid, over_capacity, transit_error : std_logic;
begin
  clk <= not clk after C_PERIOD / 2;

  dut : entity work.occupancy_manager
    generic map (G_FLOORS => G_FLOORS, G_FLOOR_CAPACITY => G_CAPACITY)
    port map (
      clk => clk, rst => rst,
      entry_pass_ab => entry_ab, entry_pass_ba => entry_ba,
      exit_pass_ab => exit_ab, exit_pass_ba => exit_ba,
      floor_pass_ab => floor_ab, floor_pass_ba => floor_ba,
      total_count => total, floor_counts => floors, transit_count => transit,
      count_valid => count_valid, over_capacity => over_capacity, transit_error => transit_error);

  p_main : process
    variable checks : natural := 0;
    variable seed1, seed2 : positive := G_SEED;

    impure function floor_value(n : natural) return natural is
    begin
      return to_integer(floors((n + 1) * C_FLOOR_W - 1 downto n * C_FLOOR_W));
    end function floor_value;

    function one_floor(n : natural) return std_logic_vector is
      variable result : std_logic_vector(G_FLOORS - 1 downto 0) := (others => '0');
    begin
      result(n) := '1';
      return result;
    end function one_floor;

    -- Olayları belirli sayıda clock boyunca uygular, sonra kaldırır.
    -- gates = giriş A'dan B'ye, giriş B'den A'ya, çıkış A'dan B'ye, çıkış B'den A'ya
    procedure events(gates : std_logic_vector(3 downto 0);
                     onto, off : std_logic_vector(G_FLOORS - 1 downto 0) := C_NO_FLOOR;
                     clocks : natural := 1) is
    begin
      if clocks > 0 then
        (entry_ab, entry_ba, exit_ab, exit_ba) <= gates;
        floor_ab <= onto;
        floor_ba <= off;
        for i in 1 to clocks loop
          wait until rising_edge(clk);
        end loop;
        (entry_ab, entry_ba, exit_ab, exit_ba) <= std_logic_vector'("0000");
        floor_ab <= C_NO_FLOOR;
        floor_ba <= C_NO_FLOOR;
      end if;
      wait for C_PERIOD / 4;
    end procedure events;

    procedure restart(value : natural := 0) is
    begin
      rst <= '1';
      events("0000", clocks => 2);
      rst <= '0';
      events("1000", clocks => value);
    end procedure restart;

    procedure expect(id : string; value : natural; valid, over, excess : std_logic) is
    begin
      check(checks, to_integer(total) = value, id, "total: expected " & integer'image(value)
            & ", got " & integer'image(to_integer(total)));
      check(checks, count_valid = valid, id, "count_valid");
      check(checks, over_capacity = over, id, "over_capacity");
      check(checks, transit_error = excess, id, "transit_error");
    end procedure expect;

    procedure start_phase(value : t_phase) is
    begin
      phase <= value;
      report "EVIDENCE " & t_phase'image(value) & " starts at " & time'image(now);
    end procedure start_phase;

    function over(value : natural) return std_logic is
    begin
      if value > C_NOMINAL then return '1'; else return '0'; end if;
    end function over;

    type t_list is array (natural range <>) of natural;
    variable starts : t_list(0 to 6);
    variable gates  : std_logic_vector(3 downto 0);
    variable minus, plus, after_minus, result : natural;
    variable valid  : std_logic;
    variable edge   : natural;

    -- Rastgele kurala uygun trafik
    type t_population is array (0 to G_FLOORS - 1) of natural;
    variable on_floor : t_population := (others => 0);
    variable on_ramp  : natural := 0;    -- bir kapıdan geçti, bir katta değil
    variable inside   : natural := 0;
    variable leaving, arriving, above : natural;
    variable any_over : std_logic;
    variable r : real;
    variable onto, off : std_logic_vector(G_FLOORS - 1 downto 0);
  begin
    -- UT-OCC-05: reset olaylara göre önceliklidir
    events("1000", C_ALL, C_NO_FLOOR, 3);
    expect("UT-OCC-05", 0, '1', '0', '0');
    check(checks, floors = 0, "UT-OCC-05", "floors are zero in reset");
    rst <= '0';

    start_phase(PH_ENTRY_EXIT);
    events("1000");   expect("UT-OCC-01", 1, '1', '0', '0');
    events("1010");   expect("UT-OCC-01", 1, '1', '0', '0');     -- giriş ve çıkış birlikte
    events("0010");   expect("UT-OCC-01", 0, '1', '0', '0');
    events("0001");   expect("UT-OCC-06", 1, '1', '0', '0');     -- çıkıştan içeri
    events("0100");   expect("UT-OCC-06", 0, '1', '0', '0');     -- girişten dışarı
    if C_TOTAL_MAX >= 2 then
      events("1001"); expect("UT-OCC-06", 2, '1', over(2), '0'); -- bir clock'ta iki varış
      events("0110"); expect("UT-OCC-06", 0, '1', '0', '0');     -- bir clock'ta iki ayrılış
    end if;

    -- UT-OCC-02: bütün katlar aynı kenarda değişir
    restart(G_FLOORS);
    start_phase(PH_FLOORS);
    check(checks, to_integer(transit) = G_FLOORS, "UT-OCC-02", "all vehicles on the ramps");
    events("0000", C_ALL);
    expect("UT-OCC-02", G_FLOORS, '1', '0', '0');
    for n in 0 to G_FLOORS - 1 loop
      check(checks, floor_value(n) = 1, "UT-OCC-02", "every floor counted once");
    end loop;
    check(checks, transit = 0, "UT-OCC-02", "nobody on the ramps");
    events("1000", C_NO_FLOOR, C_ALL);                           -- artı bir kapı olayı
    expect("UT-OCC-02", G_FLOORS + 1, '1', over(G_FLOORS + 1), '0');
    check(checks, floors = 0, "UT-OCC-02", "every floor left");
    check(checks, to_integer(transit) = G_FLOORS + 1, "UT-OCC-02", "ramp count");
    if G_FLOORS > 1 then                                         -- biri gelir, biri ayrılır
      onto := one_floor(0);
      off  := one_floor(1);
      events("0000", off);
      events("0010", onto, off);
      check(checks, floor_value(0) = 1 and floor_value(1) = 0, "UT-OCC-02", "opposite directions");
      expect("UT-OCC-02", G_FLOORS, '1', '0', '0');
    end if;

    -- UT-OCC-04: nominal kapasitenin üstünde sayı tam kalır
    restart(C_NOMINAL);
    start_phase(PH_OVER_CAPACITY);
    expect("UT-OCC-04", C_NOMINAL, '1', '0', '0');
    events("1010");   expect("UT-OCC-04", C_NOMINAL, '1', '0', '0');
    events("1000");   expect("UT-OCC-04", C_NOMINAL + 1, '1', '1', '0');
    events("1010");   expect("UT-OCC-04", C_NOMINAL + 1, '1', '1', '0');
    events("0010");   expect("UT-OCC-04", C_NOMINAL, '1', '0', '0');
    events("1000", clocks => C_TOTAL_MAX - C_NOMINAL);
    expect("UT-OCC-04", C_TOTAL_MAX, '1', '1', '0');
    events("0010", clocks => C_TOTAL_MAX - C_NOMINAL);
    expect("UT-OCC-04", C_NOMINAL, '1', '0', '0');

    -- UT-OCC-01: kritik toplamlarda bütün kapı olayı kombinasyonları
    start_phase(PH_COMBINATIONS);
    starts := (0, 1, C_NOMINAL / 2, C_NOMINAL - 1, C_NOMINAL, C_TOTAL_MAX - 1, C_TOTAL_MAX);
    for s in starts'range loop
      for g in 0 to 15 loop
        gates := std_logic_vector(to_unsigned(g, 4));
        if gates(3 downto 2) /= "11" and gates(1 downto 0) /= "11" then   -- her kapı için bir tane
          restart(starts(s));
          events(gates);
          minus := 0;
          plus  := 0;
          if gates(3) = '1' then plus  := plus + 1;  end if;
          if gates(2) = '1' then minus := minus + 1; end if;
          if gates(1) = '1' then minus := minus + 1; end if;
          if gates(0) = '1' then plus  := plus + 1;  end if;
          valid := '1';
          if minus > starts(s) then
            valid := '0';
            after_minus := 0;
          else
            after_minus := starts(s) - minus;
          end if;
          if after_minus + plus > C_TOTAL_MAX then
            valid := '0';
          end if;
          result := minimum(after_minus + plus, C_TOTAL_MAX);
          expect("UT-OCC-01", result, valid, over(result), '0');
        end if;
      end loop;
    end loop;

    -- UT-OCC-03: bütünlük kaybı reset'e kadar kalıcıdır
    start_phase(PH_LIMITS);
    restart(0);
    events("0010");                    expect("UT-OCC-03", 0, '0', '0', '0');
    events("1000");                    expect("UT-OCC-03", 1, '0', '0', '0');
    events("0010");                    expect("UT-OCC-03", 0, '0', '0', '0');
    restart(0);
    events("1010");                    expect("UT-OCC-03", 1, '0', '0', '0');  -- sıfırda
    restart(C_TOTAL_MAX);
    events("1010");                    expect("UT-OCC-03", C_TOTAL_MAX, '1', '1', '0');  -- maksimumda
    events("1000");                    expect("UT-OCC-03", C_TOTAL_MAX, '0', '1', '0');
    events("0010", clocks => C_TOTAL_MAX);
    expect("UT-OCC-03", 0, '0', '0', '0');
    restart(0);                        expect("UT-OCC-03", 0, '1', '0', '0');

    -- Kat sayacında alt taşma, başka bir kat olayı geçerliyken de
    restart(1);
    events("0000", C_NO_FLOOR, C_ALL); expect("UT-OCC-03", 1, '0', '0', '0');
    check(checks, floors = 0, "UT-OCC-03", "floor stays at zero");
    -- Kat nominal değerin üstünde, maksimumda ve ötesinde
    restart(minimum(C_FLOOR_MAX, C_TOTAL_MAX));
    onto := one_floor(0);
    events("0000", onto, clocks => G_CAPACITY);
    check(checks, over_capacity = over(minimum(C_FLOOR_MAX, C_TOTAL_MAX)), "UT-OCC-04", "floor at nominal");
    events("0000", onto);
    check(checks, over_capacity = '1' and count_valid = '1', "UT-OCC-04", "floor above nominal");
    events("0000", onto, clocks => C_FLOOR_MAX - G_CAPACITY - 1);
    check(checks, floor_value(0) = C_FLOOR_MAX and count_valid = '1', "UT-OCC-03", "floor at maximum");
    events("0000", onto, onto);
    check(checks, floor_value(0) = C_FLOOR_MAX and count_valid = '1', "UT-OCC-03",
          "opposite events at the floor maximum");
    events("0000", onto);
    check(checks, floor_value(0) = C_FLOOR_MAX and count_valid = '0', "UT-OCC-03", "floor beyond maximum");

    -- UT-OCC-07: katlarda garajdakinden fazla araç
    restart(1);
    onto := one_floor(0);
    events("0000", onto);              expect("UT-OCC-07", 1, '1', '0', '0');
    events("0010");                    expect("UT-OCC-07", 0, '0', '0', '1');
    check(checks, transit = 0, "UT-OCC-07", "transit output is 0");
    events("1000");                    expect("UT-OCC-07", 1, '0', '0', '0');
    events("0000", clocks => 5);       expect("UT-OCC-07", 1, '0', '0', '0');

    -- UT-OCC-09: toplam sayacın iki ucunda da bütün 16 kapı olayı kombinasyonu; tek bir
    -- kapının üretemeyeceği kombinasyonlar da dahil. Elle yazılmış sonuçlar: başlangıç,
    -- giren ve çıkan araçlar -> toplam ve geçerlilik.
    start_phase(PH_EXTREMES);
    for g in 0 to 15 loop
      gates := std_logic_vector(to_unsigned(g, 4));
      plus  := 0;
      minus := 0;
      if gates(3) = '1' then plus  := plus + 1;  end if;
      if gates(0) = '1' then plus  := plus + 1;  end if;
      if gates(2) = '1' then minus := minus + 1; end if;
      if gates(1) = '1' then minus := minus + 1; end if;

      restart(0);                                     -- içeride kimse yok: hiçbir çıkış mümkün değil
      events(gates);
      if minus = 0 then expect("UT-OCC-09", plus, '1', over(plus), '0');
      else              expect("UT-OCC-09", plus, '0', over(plus), '0'); end if;

      restart(1);                                     -- yalnızca bir çıkış mümkün
      events(gates);
      case minus is
        when 0      => expect("UT-OCC-09", 1 + plus, '1', over(1 + plus), '0');
        when 1      => expect("UT-OCC-09", plus, '1', over(plus), '0');
        when others => expect("UT-OCC-09", plus, '0', over(plus), '0');
      end case;

      restart(C_TOTAL_MAX);                           -- ayrılışlardan fazla varış sığmaz
      events(gates);
      if plus > minus then expect("UT-OCC-09", C_TOTAL_MAX, '0', '1', '0');
      else expect("UT-OCC-09", C_TOTAL_MAX - minus + plus, '1',
                  over(C_TOTAL_MAX - minus + plus), '0'); end if;

      restart(C_TOTAL_MAX - 1);                       -- bir boş değer
      events(gates);
      if plus = 2 and minus = 0 then expect("UT-OCC-09", C_TOTAL_MAX, '0', '1', '0');
      else expect("UT-OCC-09", C_TOTAL_MAX - 1 - minus + plus, '1',
                  over(C_TOTAL_MAX - 1 - minus + plus), '0'); end if;
    end loop;

    -- UT-OCC-09: boş bir katta zıt olaylar. Diğer katlar değişmez.
    for n in 0 to G_FLOORS - 1 loop
      restart(2);
      events("0000", one_floor(n), one_floor(n));
      for other in 0 to G_FLOORS - 1 loop
        if other = n then check(checks, floor_value(other) = 1, "UT-OCC-09", "leave and arrive at empty floor");
        else              check(checks, floor_value(other) = 0, "UT-OCC-09", "other floor unchanged"); end if;
      end loop;
      expect("UT-OCC-09", 2, '0', over(2), '0');
    end loop;

    -- UT-OCC-10: uç toplamlar. Garajda kimse yok, her kat maksimumunda.
    restart(0);
    events("0000", C_ALL, clocks => C_FLOOR_MAX);
    expect("UT-OCC-10", 0, '0', '1', '1');
    check(checks, transit = 0, "UT-OCC-10", "transit is never negative");
    -- Garaj maksimumunda, her kat boş
    restart(C_TOTAL_MAX);
    expect("UT-OCC-10", C_TOTAL_MAX, '1', '1', '0');
    check(checks, to_integer(transit) = C_TOTAL_MAX, "UT-OCC-10", "all vehicles on the ramps");
    -- "katlarda fazla araç" ile "rampalarda kimse yok" arasındaki tam sınır
    edge := minimum(C_TOTAL_MAX, G_FLOORS * C_FLOOR_MAX) - 1;
    restart(0);
    for n in 0 to G_FLOORS - 1 loop
      events("0000", one_floor(n), clocks => minimum(C_FLOOR_MAX, edge - minimum(edge, n * C_FLOOR_MAX)));
    end loop;
    events("1000", clocks => edge - 1);
    check(checks, transit_error = '1' and transit = 0, "UT-OCC-10", "one vehicle too many on the floors");
    events("1000");
    check(checks, transit_error = '0' and transit = 0, "UT-OCC-10", "floors and total agree");
    events("1000");
    check(checks, transit_error = '0' and transit = 1, "UT-OCC-10", "one vehicle on the ramps");
    check(checks, count_valid = '0', "UT-OCC-10", "integrity loss is remembered");

    -- UT-OCC-08: rastgele kurala uygun trafik, clock başına çok olay
    start_phase(PH_RANDOM);
    restart(0);
    for i in 1 to 20000 loop
      gates := "0000";
      onto  := C_NO_FLOOR;
      off   := C_NO_FLOOR;
      leaving  := 0;                                  -- rampalardan ayrılan araçlar
      arriving := 0;
      uniform(seed1, seed2, r);                       -- çıkış kapısı
      if r < 0.35 and on_ramp > leaving then
        gates(1) := '1';  leaving := leaving + 1;  inside := inside - 1;
      elsif r > 0.95 and inside < C_TOTAL_MAX - 1 then
        gates(0) := '1';  arriving := arriving + 1;  inside := inside + 1;
      end if;
      uniform(seed1, seed2, r);                       -- giriş kapısı
      if r < 0.40 and inside < C_TOTAL_MAX then
        gates(3) := '1';  arriving := arriving + 1;  inside := inside + 1;
      elsif r > 0.95 and on_ramp > leaving then
        gates(2) := '1';  leaving := leaving + 1;  inside := inside - 1;
      end if;
      for n in 0 to G_FLOORS - 1 loop
        uniform(seed1, seed2, r);
        if r < 0.3 and on_ramp > leaving and on_floor(n) < C_FLOOR_MAX then
          onto(n) := '1';  leaving := leaving + 1;  on_floor(n) := on_floor(n) + 1;
        elsif r > 0.75 and on_floor(n) > 0 then
          off(n) := '1';  arriving := arriving + 1;  on_floor(n) := on_floor(n) - 1;
        end if;
      end loop;
      on_ramp := on_ramp - leaving + arriving;
      events(gates, onto, off);
      any_over := over(inside);
      for n in 0 to G_FLOORS - 1 loop
        assert floor_value(n) = on_floor(n)
          report "CHECK_FAILED UT-OCC-08: floor count" severity error;
        if on_floor(n) > G_CAPACITY then any_over := '1'; end if;
      end loop;
      check(checks, to_integer(total) = inside and to_integer(transit) = on_ramp
            and count_valid = '1' and over_capacity = any_over and transit_error = '0',
            "UT-OCC-08", "random traffic, step " & integer'image(i));
      above := maximum(above, inside);
    end loop;
    report "random traffic: highest total " & integer'image(above);

    check(checks, not G_FORCE_FAIL, "FORCED", "intentional failure");
    report_pass("tb_occupancy_manager", checks);
    stop;
    wait;
  end process p_main;
end architecture sim;
