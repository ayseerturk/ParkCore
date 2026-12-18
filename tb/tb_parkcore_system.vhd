-- SYS: parkcore_system'in register'lı çıkışları, giriş ışığı ve göstergeleri.
--
-- Yalın bir parkcore_top aynı girişleri alır. tb_parkcore_top ile doğrulanmıştır ve burada
-- referanstır. Her clock'ta:
--   çekirdeğin her çıkışı parkcore_system'den tam olarak bir clock sonra, hepsi birlikte çıkar
--   gösterge değerleri çekirdeğin üç clock önceki değerleridir
--   yeşil yalnızca çekirdeğin kabul ettiği bir araç için ve hiçbir itiraz yokken yanar
-- Ardından ışığın doğruluk tablosuyla yönlendirilmiş durumlar, sonra hatalı rastgele trafik.
-- Register'ların arkasındaki garaj davranışının tamamı değiştirilmemiş sistem
-- testbench'leriyle test edilir (run_regression.ps1 -System).

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

use work.parkcore_pkg.all;
use work.tb_support_pkg.all;

entity tb_parkcore_system is
  generic (
    G_FLOORS      : integer  := 3;
    G_CAPACITY    : integer  := 10;
    G_RESERVATION : boolean  := false;
    G_TICK_CLOCKS : positive := 4;        -- milisaniye başına clock
    G_SEED        : positive := 1;
    G_STEPS       : natural  := 3000;
    G_FORCE_FAIL  : boolean  := false
  );
end entity tb_parkcore_system;

architecture sim of tb_parkcore_system is
  constant C_PERIOD  : time     := 1 ms / G_TICK_CLOCKS;
  constant C_FLOOR_W : positive := floor_count_width(G_CAPACITY);
  constant C_TOTAL_W : positive := total_count_width(G_FLOORS, G_CAPACITY);
  constant C_TIMEOUT : positive := 400;

  type t_core is record
    entry_open, exit_open, denied, assigned_valid, full, valid, alarm : std_logic;
    assigned       : unsigned(floor_index_width(G_FLOORS) - 1 downto 0);
    total, transit : unsigned(C_TOTAL_W - 1 downto 0);
    floors         : unsigned(G_FLOORS * C_FLOOR_W - 1 downto 0);
    percent        : unsigned(6 downto 0);
    level          : std_logic_vector(1 downto 0);
    flags          : std_logic_vector(C_FAULT_W - 1 downto 0);
  end record t_core;
  type t_history is array (1 to 3) of t_core;

  signal clk  : std_logic := '0';
  signal rst  : std_logic := '1';
  signal done : boolean   := false;
  signal a, b : std_logic_vector(G_FLOORS + 1 downto 0) := (others => '0');   -- 0 giriş, 1 çıkış, 2 + n kat
  signal emergency, ack : std_logic := '0';

  signal ref, dut_core : t_core;
  signal past          : t_history;
  signal green, red, sign_fault, data_valid, recommend_valid : std_logic;
  signal disp_total, disp_transit : unsigned(C_TOTAL_W - 1 downto 0);
  signal disp_percent : unsigned(6 downto 0);
  signal disp_lamps   : std_logic_vector(3 downto 0);
  signal occupied, free : unsigned(G_FLOORS * C_FLOOR_W - 1 downto 0);
  signal floor_percent  : unsigned(7 * G_FLOORS - 1 downto 0);
  signal floor_lamps    : std_logic_vector(4 * G_FLOORS - 1 downto 0);
  signal floor_full     : std_logic_vector(G_FLOORS - 1 downto 0);
  signal recommend      : unsigned(ref.assigned'range);

  -- Referans çekirdeğin içinde
  signal admit, zone_clear : std_logic;
  signal seq_fault, timeout, zone_b : std_logic_vector(G_FLOORS + 1 downto 0);

  signal since_reset  : natural := 0;
  signal admitted     : std_logic := '0';
  signal emergency_past : std_logic_vector(1 to 4) := (others => '0');
  signal entry_fault_past, b_past : std_logic := '0';
  signal monitor_checks, greens : natural := 0;

  -- Tam, yuvarlamasız
  function lamps_for(count, capacity : natural) return std_logic_vector is
  begin
    if count >= capacity then            return "1000";
    elsif 100 * count >= 80 * capacity then return "0100";
    elsif 100 * count >= 50 * capacity then return "0010";
    end if;
    return "0001";
  end function lamps_for;
begin
  clk <= not clk after C_PERIOD / 2 when not done else '0';

  ref_core : entity work.parkcore_top
    generic map (G_FLOORS, G_CAPACITY, 1000 * G_TICK_CLOCKS, 3, 30, 20, C_TIMEOUT, G_RESERVATION)
    port map (
      clk, rst, a(0), b(0), a(1), b(1), a(G_FLOORS + 1 downto 2), b(G_FLOORS + 1 downto 2), emergency, ack,
      ref.entry_open, ref.exit_open, ref.denied, ref.assigned, ref.assigned_valid, ref.total, ref.floors,
      ref.transit, ref.percent, ref.level, ref.full, ref.valid, ref.alarm, ref.flags);

  dut : entity work.parkcore_system
    generic map (G_FLOORS, G_CAPACITY, 1000 * G_TICK_CLOCKS, 3, 30, 20, C_TIMEOUT, G_RESERVATION)
    port map (
      clk, rst, a(0), b(0), a(1), b(1), a(G_FLOORS + 1 downto 2), b(G_FLOORS + 1 downto 2), emergency, ack,
      dut_core.entry_open, dut_core.exit_open, dut_core.denied, dut_core.assigned, dut_core.assigned_valid,
      dut_core.total, dut_core.floors, dut_core.transit, dut_core.percent, dut_core.level, dut_core.full,
      dut_core.valid, dut_core.alarm, dut_core.flags,
      green, red, sign_fault, data_valid, disp_total, disp_transit, disp_percent, disp_lamps,
      occupied, free, floor_percent, floor_lamps, floor_full, recommend, recommend_valid);

  admit      <= << signal .tb_parkcore_system.ref_core.admit : std_logic >>;
  zone_clear <= << signal .tb_parkcore_system.ref_core.entry_clear : std_logic >>;
  seq_fault  <= << signal .tb_parkcore_system.ref_core.seq_fault : std_logic_vector(G_FLOORS + 1 downto 0) >>;
  timeout    <= << signal .tb_parkcore_system.ref_core.timeout : std_logic_vector(G_FLOORS + 1 downto 0) >>;
  zone_b     <= << signal .tb_parkcore_system.ref_core.zone_b : std_logic_vector(G_FLOORS + 1 downto 0) >>;

  p_monitor : process (clk)
    variable checks   : natural := 0;
    variable expected : t_core;
    variable n_count  : natural;
    variable green_old : std_logic := '0';

    function after_reset return t_core is
      variable r : t_core;
    begin
      r.entry_open := '1';  r.exit_open := '1';  r.denied := '0';  r.assigned_valid := '0';
      r.full := '0';  r.valid := '1';  r.alarm := '0';
      r.assigned := (others => '0');  r.total := (others => '0');  r.transit := (others => '0');
      r.floors := (others => '0');  r.percent := (others => '0');  r.level := "00";  r.flags := (others => '0');
      return r;
    end function after_reset;
  begin
    if rising_edge(clk) then
      ------------------------------------------------ register'lı çıkışlar
      expected := past(1);
      if since_reset = 0 then
        expected := after_reset;                         -- ilk clock'tan önce de
      end if;
      check(checks, dut_core = expected, "SYS-REG", "outputs = core one clock earlier, or the reset values");

      ------------------------------------------------ ışık
      check(checks, red = not green, "SYS-SIGN", "red is the opposite of green");
      if green = '1' then
        check(checks, admitted = '1', "SYS-SIGN", "green only after an admission of the core");
        check(checks, dut_core.entry_open = '1' and dut_core.denied = '0' and dut_core.full = '0'
              and dut_core.flags(C_FAULT_COUNT_INTEGRITY) = '0', "SYS-SIGN",
              "green together with arm up, not refused, not full, counts valid");
        check(checks, sign_fault = '0' and entry_fault_past = '0', "SYS-SIGN", "no green with an entry sensor fault");
        check(checks, emergency_past(3) = '0', "SYS-SIGN", "no green in an emergency");
        check(checks, b_past = '0', "SYS-SIGN", "no green with a vehicle at B");
        check(checks, since_reset > 0, "SYS-SIGN", "no green in reset");
      end if;

      ------------------------------------------------ göstergeler
      if since_reset > 0 and since_reset < 3 then
        check(checks, data_valid = '0' and disp_lamps = "0000", "SYS-DISP", "dark until the first values arrive");
      elsif since_reset >= 3 then
        check(checks, data_valid = past(3).valid, "SYS-DISP", "validity belongs to the same clock as the counts");
        check(checks, disp_total = past(3).total and occupied = past(3).floors and disp_percent = past(3).percent,
              "SYS-DISP", "counts and percentage of the core three clocks earlier");
        if past(3).valid = '1' then
          check(checks, disp_transit = past(3).transit and disp_lamps = lamps_for(to_integer(past(3).total),
                G_FLOORS * G_CAPACITY), "SYS-DISP", "ramps and garage colour");
        else
          check(checks, disp_lamps = "0000" and disp_transit = 0, "SYS-DISP", "garage dark if not valid");
        end if;
        for n in 0 to G_FLOORS - 1 loop
          n_count := to_integer(past(3).floors((n + 1) * C_FLOOR_W - 1 downto n * C_FLOOR_W));
          check(checks, floor_percent(7 * n + 6 downto 7 * n) = minimum(100, n_count * 100 / G_CAPACITY),
                "SYS-DISP", "floor percentage");
          if past(3).valid = '1' then
            check(checks, floor_lamps(4 * n + 3 downto 4 * n) = lamps_for(n_count, G_CAPACITY)
                  and free((n + 1) * C_FLOOR_W - 1 downto n * C_FLOOR_W) = maximum(0, G_CAPACITY - n_count)
                  and (floor_full(n) = '1') = (n_count >= G_CAPACITY), "SYS-DISP", "floor colour, free places, full");
          else
            check(checks, floor_lamps(4 * n + 3 downto 4 * n) = "0000" and floor_full(n) = '0'
                  and free((n + 1) * C_FLOOR_W - 1 downto n * C_FLOOR_W) = 0, "SYS-DISP", "floor dark if not valid");
          end if;
        end loop;
      end if;
      if since_reset = 0 then
        check(checks, recommend_valid /= '1', "SYS-REC", "no recommendation in reset");
      else
        check(checks, (recommend_valid = '1') = (dut_core.assigned_valid = '1' and dut_core.denied = '0'
              and dut_core.flags(C_FAULT_COUNT_INTEGRITY) = '0' and emergency_past(3) = '0'),
              "SYS-REC", "recommendation only if it can be followed");
        check(checks, recommend_valid = '0' or recommend = dut_core.assigned, "SYS-REC", "floor of the core");
      end if;

      ------------------------------------------------ geçmiş
      past <= ref & past(1 to 2);
      emergency_past <= emergency & emergency_past(1 to 3);
      if rst = '1' then emergency_past <= (others => '0'); end if;
      entry_fault_past <= (seq_fault(0) or timeout(0)) and not rst;
      b_past <= zone_b(0);
      if rst = '1' then since_reset <= 0; else since_reset <= since_reset + 1; end if;
      if rst = '1' or (zone_clear = '1' and admit = '0') then admitted <= '0'; elsif admit = '1' then admitted <= '1'; end if;
      if green = '1' and green_old = '0' then greens <= greens + 1; end if;
      green_old := green;
      monitor_checks <= checks;
    end if;
  end process p_monitor;

  p_main : process
    variable checks : natural := 0;
    variable seed1, seed2 : positive := G_SEED;

    impure function random(count : positive) return natural is
      variable r : real;
    begin
      uniform(seed1, seed2, r);
      return natural(floor(r * real(count)));
    end function random;

    procedure clocks(count : positive) is
    begin
      for i in 1 to count loop wait until rising_edge(clk); end loop;
      wait for C_PERIOD / 10;
    end procedure clocks;

    procedure ms(count : natural) is
    begin
      if count > 0 then clocks(count * G_TICK_CLOCKS); end if;
    end procedure ms;

    procedure sensors(zone : natural; value : std_logic_vector(1 downto 0); duration : natural := 8) is
    begin
      a(zone) <= value(1);
      b(zone) <= value(0);
      ms(duration);
    end procedure sensors;

    procedure forward(zone : natural) is
    begin
      sensors(zone, "10");  sensors(zone, "11");  sensors(zone, "01");  sensors(zone, "00");
    end procedure forward;

    procedure backward(zone : natural) is
    begin
      sensors(zone, "01");  sensors(zone, "11");  sensors(zone, "10");  sensors(zone, "00");
    end procedure backward;

    procedure prepare(vehicles : natural) is      -- park edildi, kollar aşağıda
    begin
      a <= (others => '0');  b <= (others => '0');  emergency <= '0';  ack <= '0';
      rst <= '1';  ms(2);  rst <= '0';  ms(70);
      for i in 0 to vehicles - 1 loop
        forward(0);
        forward(2 + i mod G_FLOORS);
      end loop;
      ms(70);
    end procedure prepare;

    -- Doğruluk tablosunun bir satırı
    procedure expect(text : string; sign, arm : std_logic; more : boolean := true) is
    begin
      report "ROW " & text & ": green=" & std_logic'image(green) & " arm_up=" & std_logic'image(dut_core.entry_open)
        & " denied=" & std_logic'image(dut_core.denied) & " full=" & std_logic'image(dut_core.full)
        & " counts_valid=" & std_logic'image(dut_core.valid) & " sign_fault=" & std_logic'image(sign_fault)
        & " recommend=" & std_logic'image(recommend_valid);
      check(checks, green = sign and dut_core.entry_open = arm and more, "SYS-ROW", text);
    end procedure expect;

    -- Acil durumdan sonra kollar yukarı kalkana kadar geçen clock; giriş iki kenar arasında değişir
    procedure emergency_latency is
      variable count : natural := 0;
    begin
      check(checks, dut_core.entry_open = '0' and dut_core.exit_open = '0', "SYS-EMG", "arms down before");
      emergency <= '1';
      while (dut_core.entry_open = '0' or dut_core.exit_open = '0') and count < 20 loop
        wait until rising_edge(clk);
        wait for C_PERIOD / 10;
        count := count + 1;
      end loop;
      report "LATENCY emergency to both arms up: " & integer'image(count) & " clocks";
      check(checks, count = 4, "SYS-EMG", "four clocks: two synchronizer, gate FSM, output register");
    end procedure emergency_latency;
  begin
    if G_FORCE_FAIL then check(checks, false, "FORCED", "requested by generic"); end if;
    wait for C_PERIOD / 10;
    check(checks, dut_core.entry_open = '1' and dut_core.exit_open = '1' and green = '0', "SYS-RST",
          "before the first clock: arms up, red");
    clocks(1);
    check(checks, dut_core.entry_open = '1' and dut_core.exit_open = '1' and green = '0', "SYS-RST", "in reset");

    ------------------------------------------------ doğruluk tablosu, 3 x 10
    if G_FLOORS = 3 and G_CAPACITY = 10 then
      prepare(0);
      expect("idle", '0', '0');
      sensors(0, "10");  expect("admitted, vehicle at A", '1', '1', recommend_valid = '1');
      sensors(0, "11");  expect("vehicle under the arm", '0', '1');
      sensors(0, "01");  sensors(0, "00");
      expect("vehicle has passed, arm still up", '0', '1');
      sensors(0, "10");  expect("next vehicle, arm still up, admitted", '1', '1');
      sensors(0, "00");  expect("it turned back", '0', '1');

      prepare(29);
      sensors(0, "10");  expect("last free place", '1', '1');
      sensors(0, "11");  sensors(0, "01");  sensors(0, "00");
      sensors(0, "10");  expect("follower refused, arm still up", '0', '1', dut_core.denied = '1' and recommend_valid = '0');
      ms(60);            expect("it waits, arm stays up over the zone", '0', '1');
      sensors(0, "00");  ms(70);
      sensors(0, "10");  expect("garage full, arm down", '0', '0', dut_core.denied = '1' and recommend_valid = '0');
      ms(450);           expect("refused vehicle waits longer than the time limit", '0', '0', sign_fault = '0');
      backward(2);  forward(1);  ms(3);
      expect("a place became free while waiting", '1', '1');
      sensors(0, "00");

      prepare(29);
      sensors(0, "10");  backward(1);
      expect("a wrong-way vehicle took the last place first", '0', '1', dut_core.full = '1');
      sensors(0, "00");

      prepare(5);
      sensors(0, "10");  sensors(0, "11");  sensors(0, "01");  sensors(0, "11");  sensors(0, "10");
      expect("follower at A, zone was never free", '0', '1');
      sensors(0, "11");  sensors(0, "01");  sensors(0, "00");
      expect("it drove in all the same: not prevented, two counted as one", '0', '1', dut_core.total = 6);

      prepare(5);
      emergency_latency;
      emergency <= '0';  ms(70);
      sensors(0, "10");  expect("before the emergency", '1', '1');
      emergency <= '1';  clocks(3);
      expect("three clocks after the emergency", '0', '1');
      ms(50);            expect("emergency, vehicle at A", '0', '1', recommend_valid = '0');
      emergency <= '0';  ms(5);
      expect("emergency over, admitted before", '1', '1');
      sensors(0, "00");

      prepare(5);
      sensors(0, "10");
      rst <= '1';  clocks(1);
      expect("first clock of a reset, vehicle at A", '0', '1', dut_core.total = 0);
      clocks(3);  rst <= '0';  clocks(1);
      expect("first clock after the reset", '0', '1');
      ms(100);           expect("the same vehicle", '0', '1');
      sensors(0, "00");  sensors(0, "10");
      expect("it went back and arrived again", '1', '1');
      sensors(0, "00");

      prepare(5);
      rst <= '1';  clocks(1);
      expect("reset with the arms down: both go up", '0', '1', dut_core.exit_open = '1');
      rst <= '0';  ms(70);
      expect("idle after the reset", '0', '0');

      prepare(5);
      sensors(0, "10", 390);  expect("stands at A, before the time limit", '1', '1');
      ms(25);                 expect("sensor A stuck or vehicle not moving: time limit", '0', '1', sign_fault = '1');
      ack <= '1';  ms(3);
      expect("while alarm_ack is high, cause still there", '0', '1', sign_fault = '1');
      ack <= '0';  ms(5);
      expect("acknowledged, cause still there", '0', '1', sign_fault = '1');
      sensors(0, "00");       expect("cause gone, not acknowledged", '0', '1', sign_fault = '1');
      sensors(0, "10");       expect("next vehicle, not acknowledged: sign red, arm follows the core", '0', '1');
      sensors(0, "00");
      ack <= '1';  ms(3);  ack <= '0';
      sensors(0, "10");       expect("after alarm_ack", '1', '1', sign_fault = '0');
      sensors(0, "00");

      prepare(5);
      sensors(0, "11");  expect("both sensors at once: impossible order", '0', '0', sign_fault = '1');
      sensors(0, "00");  sensors(0, "10");
      expect("vehicle at A after it", '0', '1', sign_fault = '1');
      sensors(0, "00");

      prepare(5);
      sensors(0, "01", 410);  expect("sensor B stuck at 1", '0', '0', sign_fault = '1');
      sensors(0, "11");       expect("vehicle at A, B stuck: entry stays shut", '0', '0');

      prepare(5);
      sensors(0, "10");  sensors(0, "00");  sensors(0, "10");
      expect("sensor B dead: not detectable here, green", '1', '1');
      sensors(0, "00");

      prepare(5);
      sensors(2, "11");  sensors(2, "00");
      sensors(0, "10");  expect("sensor fault on a floor only", '1', '1', dut_core.alarm = '1' and sign_fault = '0');
      sensors(0, "00");

      prepare(5);
      for i in 1 to 6 loop forward(2); end loop;
      expect("counts not valid, no vehicle", '0', '0', dut_core.valid = '0' and data_valid = '0' and disp_lamps = "0000");
      sensors(0, "10");
      expect("counts not valid, vehicle at A: sign red, arm follows the core", '0', '1', recommend_valid = '0');
      ack <= '1';  ms(3);  ack <= '0';  ms(5);
      expect("not cleared by alarm_ack", '0', '1');
      sensors(0, "00");
    end if;

    ------------------------------------------------ rastgele
    prepare(0);
    for i in 1 to G_STEPS loop
      case random(40) is
        when 0        => emergency <= not emergency;  ms(random(6));
        when 1        => ack <= '1';  ms(1);  ack <= '0';
        when 2        => if random(6) = 0 then rst <= '1';  clocks(1);  rst <= '0'; end if;
        when 3        => if random(8) = 0 then a(random(G_FLOORS + 2)) <= '1';  b(random(G_FLOORS + 2)) <= '1'; end if;
                         ms(random(10));
        when 4 | 5    => ms(random(60));
        when 6 to 8   => forward(1);
        when 9 to 11  => if random(3) = 0 then backward(2 + random(G_FLOORS)); end if;
        when 12 to 24 => sensors(0, "10", 1 + random(9));  sensors(0, "11", 1 + random(9));
                         sensors(0, "01", 1 + random(9));  sensors(0, "00", random(9));
        when 25       => sensors(0, "10", random(9));  sensors(0, "00", random(9));
        when 26       => wait for random(250) * 1 us;  a(0) <= not a(0);  ms(random(8));
        when 27       => if random(10) = 0 then sensors(0, "10", 420);  sensors(0, "00"); end if;
        when others   => forward(2 + random(G_FLOORS));
      end case;
      if emergency = '1' and random(4) = 0 then emergency <= '0'; end if;
      if dut_core.valid = '0' and random(12) = 0 then prepare(random(minimum(G_FLOORS * G_CAPACITY, 12))); end if;
    end loop;
    check(checks, G_STEPS < 1000 or greens > 5, "SYS-COV", "the sign was green in the random part");
    report "COVERAGE green phases: " & integer'image(greens);

    report_pass("tb_parkcore_system", checks + monitor_checks);
    done <= true;
    wait;
  end process p_main;
end architecture sim;
