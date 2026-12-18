-- GL: parkcore_top'un sentezlenmiş ya da implemente edilmiş netlist'inin kendi kendini denetleyen testi.
--
-- Vivado netlist'i generic'ler olmadan ve std_logic_vector portlarla yazar; bu yüzden
-- tb_parkcore_top ona bağlanamaz. Bu testbench bağlanabilir. Şunlar için yazılmıştır:
--   Run Post-Synthesis Functional / Timing Simulation
--   Run Post-Implementation Functional / Timing Simulation
-- G_CLK_HZ = 1000 ve kısa sürelerle oluşturulan synth_gate run'ı ile birlikte:
-- bir clock bir "milisaniye"dir; filtre 3, bekleme 30, kol hareketi 20, zaman aşımı 400 clock.
-- Clock'un kendisi timing kısıtının hızı olan 100 MHz ile çalışır.
-- RTL ile çalışamaz; bunu tb_parkcore_top yapar.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library std;
use std.env.all;

use work.parkcore_pkg.all;
use work.tb_support_pkg.all;

entity tb_gate_level is
  generic (
    G_FLOORS   : t_floors         := 3;        -- netlist ile aynı olmalı
    G_CAPACITY : t_floor_capacity := 10;
    G_VEHICLES : natural          := 0;        -- doldurma testindeki araç sayısı, 0: dolana kadar
    G_RESERVATION : boolean       := false;    -- netlist ile aynı olmalı
    G_PERIOD_PS : positive        := 10_000;   -- integer, böylece Vivado değiştirebilir
    G_SKEW_PS   : positive        := 3_000     -- girişler yükselen kenardan sonra değişir
  );
end entity tb_gate_level;

architecture sim of tb_gate_level is
  constant C_PERIOD : time := G_PERIOD_PS * 1 ps;
  constant C_SKEW   : time := G_SKEW_PS * 1 ps;
  constant C_ZONES : positive := G_FLOORS + 2;                     -- 0 giriş, 1 çıkış, 2 + n kat
  constant C_TOP   : positive := G_FLOORS * G_CAPACITY;
  constant C_TOTAL_W : positive := total_count_width(G_FLOORS, G_CAPACITY);
  constant C_FLOOR_W : positive := floor_count_width(G_CAPACITY);
  constant C_INDEX_W : positive := floor_index_width(G_FLOORS);

  component parkcore_top is
    port (
      clk, rst                           : in  std_logic;
      entry_sensor_a, entry_sensor_b     : in  std_logic;
      exit_sensor_a, exit_sensor_b       : in  std_logic;
      floor_sensor_a, floor_sensor_b     : in  std_logic_vector(G_FLOORS - 1 downto 0);
      emergency, alarm_ack               : in  std_logic;
      entry_barrier_open, exit_barrier_open, entry_denied : out std_logic;
      assigned_floor                     : out std_logic_vector(C_INDEX_W - 1 downto 0);
      assigned_valid                     : out std_logic;
      total_count                        : out std_logic_vector(C_TOTAL_W - 1 downto 0);
      floor_counts                       : out std_logic_vector(G_FLOORS * C_FLOOR_W - 1 downto 0);
      transit_count                      : out std_logic_vector(C_TOTAL_W - 1 downto 0);
      occupancy_percent                  : out std_logic_vector(6 downto 0);
      occupancy_level                    : out std_logic_vector(1 downto 0);
      garage_full, count_valid, alarm    : out std_logic;
      fault_flags                        : out std_logic_vector(5 downto 0)
    );
  end component parkcore_top;

  type t_part is (PT_RESET, PT_LIFECYCLE, PT_REVERSAL, PT_TOGETHER, PT_FILL, PT_FULL,
                  PT_EMERGENCY, PT_FAULTS, PT_RECOVERY, PT_ON_THE_WAY);
  signal part : t_part := PT_RESET;                 -- dalga biçimi için etiket

  signal clk : std_logic := '0';
  signal rst : std_logic := '1';
  signal a, b : std_logic_vector(C_ZONES - 1 downto 0) := (others => '0');
  signal emergency, alarm_ack : std_logic := '0';
  signal entry_open, exit_open, denied, assigned_valid, full, count_valid, alarm : std_logic;
  signal assigned       : std_logic_vector(C_INDEX_W - 1 downto 0);
  signal total, transit : std_logic_vector(C_TOTAL_W - 1 downto 0);
  signal floors         : std_logic_vector(G_FLOORS * C_FLOOR_W - 1 downto 0);
  signal percent        : std_logic_vector(6 downto 0);
  signal level          : std_logic_vector(1 downto 0);
  signal flags          : std_logic_vector(5 downto 0);
begin
  clk <= not clk after C_PERIOD / 2;

  dut : component parkcore_top
    port map (
      clk => clk, rst => rst,
      entry_sensor_a => a(0), entry_sensor_b => b(0), exit_sensor_a => a(1), exit_sensor_b => b(1),
      floor_sensor_a => a(C_ZONES - 1 downto 2), floor_sensor_b => b(C_ZONES - 1 downto 2),
      emergency => emergency, alarm_ack => alarm_ack,
      entry_barrier_open => entry_open, exit_barrier_open => exit_open, entry_denied => denied,
      assigned_floor => assigned, assigned_valid => assigned_valid, total_count => total,
      floor_counts => floors, transit_count => transit, occupancy_percent => percent,
      occupancy_level => level, garage_full => full, count_valid => count_valid,
      alarm => alarm, fault_flags => flags);

  p_main : process
    variable checks : natural := 0;
    type t_counts is array (0 to G_FLOORS - 1) of natural;
    variable ref_floor : t_counts := (others => 0);
    variable ref_total : natural := 0;
    variable ref_flags : std_logic_vector(5 downto 0) := "000000";
    variable last      : natural;

    procedure clocks(count : positive) is
    begin
      for i in 1 to count loop wait until rising_edge(clk); end loop;
      wait for C_SKEW;
    end procedure clocks;

    -- Her çıkış referansla karşılaştırılır. Bilinmeyen bir değer de hata sayılır.
    procedure compare(id : string) is
      variable sum : natural := 0;
      variable share : natural;
      variable expected_level : std_logic_vector(1 downto 0);
    begin
      check(checks, not is_x(entry_open & exit_open & denied & assigned_valid & full & count_valid & alarm
            & assigned & total & transit & floors & percent & level & flags), id, "an output is unknown");
      for n in ref_floor'range loop
        check(checks, unsigned(floors((n + 1) * C_FLOOR_W - 1 downto n * C_FLOOR_W)) = ref_floor(n), id,
              "count of floor " & integer'image(n + 1));
        sum := sum + ref_floor(n);
      end loop;
      check(checks, unsigned(total) = ref_total, id, "total");
      check(checks, unsigned(transit) = ref_total - sum, id, "transit = total - floors");
      share := minimum(100, ref_total * 100 / C_TOP);
      if share = 100 then   expected_level := "11";
      elsif share >= 80 then expected_level := "10";
      elsif share >= 50 then expected_level := "01";
      else                   expected_level := "00";
      end if;
      check(checks, unsigned(percent) = share and level = expected_level, id, "percentage and level");
      check(checks, (full = '1') = (ref_total >= C_TOP), id, "full");
      check(checks, flags = ref_flags and (alarm = '1') = (ref_flags /= "000000"), id, "fault flags");
      check(checks, count_valid = '1', id, "count_valid");
    end procedure compare;

    procedure sensors(zone : natural; value : std_logic_vector(1 downto 0); time_clocks : positive := 12) is
    begin
      a(zone) <= value(1);
      b(zone) <= value(0);
      clocks(time_clocks);
    end procedure sensors;

    procedure forward(zone : natural) is
    begin
      sensors(zone, "10");  sensors(zone, "11");  sensors(zone, "01");  sensors(zone, "00");
    end procedure forward;

    procedure backward(zone : natural) is
    begin
      sensors(zone, "01");  sensors(zone, "11");  sensors(zone, "10");  sensors(zone, "00");
    end procedure backward;
  begin
    -- 100 ns: Xilinx simülasyon modellerinin içindeki global reset
    wait for 200 ns;
    clocks(10);
    check(checks, entry_open = '1' and exit_open = '1', "GL-01", "barriers open during reset");
    rst <= '0';
    clocks(100);
    check(checks, entry_open = '0' and exit_open = '0' and assigned_valid = '0', "GL-01", "closed, idle");
    compare("GL-01");

    part <= PT_LIFECYCLE;
    sensors(0, "10");
    check(checks, entry_open = '1' and assigned_valid = '1' and unsigned(assigned) = 0, "GL-02", "floor 1 assigned");
    sensors(0, "11");
    sensors(0, "01");
    compare("GL-02");                                -- henüz sayılmadı
    sensors(0, "00");       ref_total := 1;       compare("GL-02");
    forward(2);             ref_floor(0) := 1;    compare("GL-02");
    backward(2);            ref_floor(0) := 0;    compare("GL-02");
    sensors(1, "10");
    check(checks, exit_open = '1', "GL-02", "exit opens");
    sensors(1, "11");  sensors(1, "01");  sensors(1, "00");
    ref_total := 0;                               compare("GL-02");

    part <= PT_REVERSAL;
    sensors(0, "10");  sensors(0, "11");  sensors(0, "01");  sensors(0, "11");  sensors(0, "10");
    sensors(0, "00");
    compare("GL-03");
    sensors(0, "11", 2);  sensors(0, "00");          -- filtreden kısa
    compare("GL-03");

    part <= PT_TOGETHER;                             -- sonra giriş, çıkış ve bir kat aynı clock'ta
    forward(0);  forward(0);  forward(2);
    ref_total := 2;  ref_floor(0) := 1;
    compare("GL-04");
    a(0) <= '1';  a(1) <= '1';  a(C_ZONES - 1) <= '1';  clocks(12);
    b(0) <= '1';  b(1) <= '1';  b(C_ZONES - 1) <= '1';  clocks(12);
    a(0) <= '0';  a(1) <= '0';  a(C_ZONES - 1) <= '0';  clocks(12);
    b(0) <= '0';  b(1) <= '0';  b(C_ZONES - 1) <= '0';  clocks(12);
    ref_floor(G_FLOORS - 1) := ref_floor(G_FLOORS - 1) + 1;          -- toplam: bir giren, bir çıkan
    compare("GL-04");
    rst <= '1';  clocks(5);  rst <= '0';  clocks(100);
    ref_total := 0;  ref_floor := (others => 0);
    compare("GL-04");

    part <= PT_FILL;
    last := C_TOP;
    if G_VEHICLES /= 0 then last := minimum(G_VEHICLES, C_TOP); end if;
    for n in 0 to last - 1 loop
      sensors(0, "10");
      check(checks, unsigned(assigned) = n mod G_FLOORS, "GL-05", "equal floors: lowest number first");
      sensors(0, "11");  sensors(0, "01");  sensors(0, "00");
      forward(2 + n mod G_FLOORS);
      ref_total := n + 1;
      ref_floor(n mod G_FLOORS) := ref_floor(n mod G_FLOORS) + 1;
      compare("GL-05");
    end loop;

    part <= PT_FULL;
    clocks(100);
    if last = C_TOP then
      sensors(0, "10", 600);
      check(checks, entry_open = '0' and denied = '1', "GL-06", "refused at the closed arm, no timeout");
      compare("GL-06");
      backward(2);  ref_floor(0) := ref_floor(0) - 1;
      check(checks, entry_open = '0' and denied = '1', "GL-06", "a vehicle on the ramp is still inside");
      forward(1);   ref_total := ref_total - 1;
      check(checks, entry_open = '1' and denied = '0' and unsigned(assigned) = 0, "GL-06", "admitted to floor 1");
      sensors(0, "00", 100);                         -- geri döner
      compare("GL-06");
    end if;

    part <= PT_EMERGENCY;
    emergency <= '1';
    clocks(5);
    check(checks, entry_open = '1' and exit_open = '1' and denied = '0', "GL-07", "both open");
    clocks(300);
    check(checks, entry_open = '1' and exit_open = '1', "GL-07", "both stay open");
    emergency <= '0';
    clocks(100);
    check(checks, entry_open = '0' and exit_open = '0', "GL-07", "normal operation");
    compare("GL-07");

    part <= PT_FAULTS;
    sensors(2, "11");   ref_flags := "000001";  compare("GL-08");      -- ikisi aynı anda
    sensors(2, "00");
    sensors(1, "10", 450);  ref_flags := "000011";  compare("GL-08");  -- takılı
    check(checks, exit_open = '1', "GL-08", "arm stays up over a standing vehicle");
    sensors(1, "00");
    forward(0);         ref_total := ref_total + 1;  compare("GL-08");
    backward(0);        ref_flags := "010011";  ref_total := ref_total - 1;  compare("GL-08");
    alarm_ack <= '1';  clocks(6);  alarm_ack <= '0';  clocks(6);
    ref_flags := "000000";                      compare("GL-08");

    part <= PT_RECOVERY;                             -- girişte araç varken reset
    sensors(0, "10");  sensors(0, "11");
    rst <= '1';  clocks(5);  rst <= '0';  clocks(50);
    check(checks, entry_open = '1', "GL-09", "open until the zone is clear");
    sensors(0, "01");  sensors(0, "00", 100);
    ref_total := 0;  ref_floor := (others => 0);
    compare("GL-09");                                -- geliş yönü bilinmiyor: sayılmaz
    check(checks, entry_open = '0', "GL-09", "closed again");
    forward(0);         ref_total := 1;         compare("GL-09");

    part <= PT_ON_THE_WAY;                           -- ilk araç 1. kata gidiyor
    last := 0;
    if G_RESERVATION and G_FLOORS > 1 then last := 1; end if;
    sensors(0, "10");
    check(checks, unsigned(assigned) = last, "GL-10", "floor 1 is empty, but reserved in the optional mode");
    sensors(0, "11");  sensors(0, "01");  sensors(0, "00");
    ref_total := 2;                             compare("GL-10");
    forward(2 + last);  ref_floor(last) := 1;   compare("GL-10");
    sensors(0, "10");
    -- Varsayılan: 1. katta varan araç var, 2. kat boş. İsteğe bağlı mod: 2. katta varan araç
    -- var, 1. kat hâlâ rezerve, 3. kat boş.
    if G_FLOORS > 2 then
      check(checks, unsigned(assigned) = last + 1, "GL-10", "next empty floor");
    end if;
    sensors(0, "00");
    compare("GL-10");

    report_pass("tb_gate_level", checks);
    stop;
    wait;
  end process p_main;
end architecture sim;
