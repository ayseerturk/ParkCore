-- IT-19: floor_allocator'ın iki modunu karşılaştırmak için rampalarda birkaç aracın
-- bulunduğu yoğun trafik (F-03). İki mod için aynı sürücü modeli ve aynı seed.
-- Sürücülerin G_FOLLOW_PERCENT kadarı ışıktaki kata, diğerleri rastgele bir kata gider.
-- Birkaç araç hiçbir kata uğramadan yeniden ayrılır.
--   missed : bütün yerleri dolu ya da zaten söz verilmiş bir kata gönderildi
--   above  : zaten dolu olan bir kata varışlar
-- Her koşuda denetlenir: tam sayılar, korunum, kapasitenin üstünde kabul yok.
-- Yalnızca bütün sürücüler ışığa uyuyorsa ve mod açıksa denetlenir: missed = 0, above = 0.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library std;
use std.env.all;

use work.parkcore_pkg.all;
use work.tb_support_pkg.all;

entity tb_traffic is
  generic (
    G_RESERVATION    : boolean  := false;
    G_FOLLOW_PERCENT : natural  := 100;
    G_NO_VISIT_PERCENT : natural := 0;
    G_SEED           : positive := 1;
    G_STEPS          : natural  := 20000;
    G_FORCE_FAIL     : boolean  := false
  );
end entity tb_traffic;

architecture sim of tb_traffic is
  constant C_FLOORS   : positive := 3;
  constant C_CAPACITY : positive := 10;
  constant C_NOMINAL  : positive := C_FLOORS * C_CAPACITY;

  signal clk : std_logic := '0';
  signal rst : std_logic := '1';
  signal sensor_a, sensor_b : std_logic_vector(C_FLOORS + 1 downto 0) := (others => '0');
  signal entry_open, exit_open, denied, assigned_valid, full, count_valid, alarm : std_logic;
  signal assigned       : unsigned(1 downto 0);
  signal total, transit : unsigned(5 downto 0);
  signal floors         : unsigned(14 downto 0);
  signal percent        : unsigned(6 downto 0);
  signal level          : std_logic_vector(1 downto 0);
  signal flags          : std_logic_vector(5 downto 0);
begin
  clk <= not clk after 500 us;

  dut : entity work.parkcore_top
    generic map (G_FLOORS => C_FLOORS, G_FLOOR_CAPACITY => C_CAPACITY, G_CLK_HZ => 1000,
                 G_FILTER_MS => 3, G_HOLD_OPEN_MS => 30, G_CLOSE_TRAVEL_MS => 20,
                 G_PASSAGE_TIMEOUT_MS => 4000, G_RESERVATION_EN => G_RESERVATION)
    port map (
      clk => clk, rst => rst,
      entry_sensor_a => sensor_a(0), entry_sensor_b => sensor_b(0),
      exit_sensor_a => sensor_a(1), exit_sensor_b => sensor_b(1),
      floor_sensor_a => sensor_a(C_FLOORS + 1 downto 2),
      floor_sensor_b => sensor_b(C_FLOORS + 1 downto 2),
      emergency => '0', alarm_ack => '0',
      entry_barrier_open => entry_open, exit_barrier_open => exit_open, entry_denied => denied,
      assigned_floor => assigned, assigned_valid => assigned_valid,
      total_count => total, floor_counts => floors, transit_count => transit,
      occupancy_percent => percent, occupancy_level => level, garage_full => full,
      count_valid => count_valid, alarm => alarm, fault_flags => flags);

  p_main : process
    variable checks : natural := 0;
    variable seed1, seed2 : positive := G_SEED;
    variable r : real;

    type t_list is array (0 to C_FLOORS - 1) of natural;
    -- Bir sensör bölgesindeki araç; yer 1 A'da, 2 ikisinde de, 3 B'de, 4 ve 0 gitmiş
    type t_zone is record
      busy    : boolean;
      forward : boolean;
      place   : natural range 0 to 4;
    end record t_zone;
    type t_zones is array (0 to C_FLOORS + 1) of t_zone;
    variable zones : t_zones := (others => (false, true, 0));

    variable heading  : t_list := (others => 0);   -- rampalarda, bu kata gidiyor
    variable parked   : t_list := (others => 0);
    variable leaving  : natural := 0;              -- çıkışa giden rampalarda
    variable sent_to, goes_to : natural := 0;
    variable inside : natural := 0;
    variable admitted, missed, above, refused : natural := 0;
    variable departure_rate : real := 0.5;
    variable on_ramps : natural;

    impure function chance(p : real) return boolean is
    begin
      uniform(seed1, seed2, r);
      return r < p;
    end function chance;

    procedure move(z : natural) is
    begin
      if not zones(z).busy then
        if z = 0 then
          if chance(0.2) then zones(0) := (true, true, 1); end if;
        elsif z = 1 then
          if leaving > 0 and chance(0.2) then
            zones(1) := (true, true, 1);
            leaving  := leaving - 1;
          end if;
        elsif heading(z - 2) > 0 and chance(0.03) then
          zones(z) := (true, true, 1);
          heading(z - 2) := heading(z - 2) - 1;
        elsif parked(z - 2) > 0 and chance(0.03 * departure_rate) then
          zones(z) := (true, false, 3);
          parked(z - 2) := parked(z - 2) - 1;
        end if;
      elsif z = 0 and zones(0).place = 1 and (entry_open = '0' or denied = '1') then
        if denied = '1' and chance(0.05) then      -- reddedilen sürücü vazgeçer
          zones(0) := (false, true, 0);
          refused  := refused + 1;
        end if;
      elsif z = 0 and zones(0).place = 1 and chance(0.10) then
        zones(0) := (false, true, 0);              -- kabul edilen sürücü geri döner
      elsif z = 1 and zones(1).place = 1 and exit_open = '0' then
        null;
      elsif zones(z).forward then
        zones(z).place := zones(z).place + 1;
        if z = 0 and zones(0).place = 2 then
          sent_to := to_integer(assigned);
          check(checks, assigned_valid = '1', "IT-19", "admitted vehicle has an assignment");
          check(checks, inside < C_NOMINAL, "IT-19", "admitted below capacity only");
        end if;
        if zones(z).place = 4 then
          zones(z).busy := false;
          if z = 0 then
            admitted := admitted + 1;
            inside   := inside + 1;
            if parked(sent_to) + heading(sent_to) >= C_CAPACITY then missed := missed + 1; end if;
            goes_to := sent_to;
            if not chance(real(G_FOLLOW_PERCENT) / 100.0) then
              uniform(seed1, seed2, r);
              goes_to := integer(floor(r * real(C_FLOORS)));
            end if;
            if G_NO_VISIT_PERCENT > 0 and chance(real(G_NO_VISIT_PERCENT) / 100.0) then
              leaving := leaving + 1;
            else
              heading(goes_to) := heading(goes_to) + 1;
            end if;
          elsif z = 1 then
            inside := inside - 1;
          else
            if parked(z - 2) >= C_CAPACITY then above := above + 1; end if;
            parked(z - 2) := parked(z - 2) + 1;
          end if;
        end if;
      else
        zones(z).place := zones(z).place - 1;
        if zones(z).place = 0 then
          zones(z).busy := false;
          leaving := leaving + 1;
        end if;
      end if;
      sensor_a(z) <= '0';
      sensor_b(z) <= '0';
      if zones(z).busy and zones(z).place <= 2 then sensor_a(z) <= '1'; end if;
      if zones(z).busy and zones(z).place >= 2 then sensor_b(z) <= '1'; end if;
    end procedure move;
  begin
    wait for 130 us;
    wait for 10 ms;
    rst <= '0';
    wait for 100 ms;

    for step in 1 to G_STEPS loop
      if step mod 4000 = 0 then uniform(seed1, seed2, departure_rate); end if;
      for z in zones'range loop move(z); end loop;
      wait for 12 ms;

      on_ramps := inside;
      for n in parked'range loop
        -- Ayrılan bir araç, bölgesi boşalana kadar sayılır
        on_ramps := on_ramps - parked(n);
        if zones(n + 2).busy and not zones(n + 2).forward then on_ramps := on_ramps - 1; end if;
        check(checks, to_integer(floors((n + 1) * 5 - 1 downto n * 5)) = parked(n)
              + boolean'pos(zones(n + 2).busy and not zones(n + 2).forward), "IT-19", "floor count");
      end loop;
      check(checks, total = inside and total <= C_NOMINAL, "IT-19", "total count, never above capacity");
      check(checks, transit = on_ramps, "IT-19", "transit count");
      check(checks, count_valid = '1', "IT-19", "counts valid");
    end loop;

    report "TRAFFIC reservation=" & boolean'image(G_RESERVATION)
      & " follow=" & integer'image(G_FOLLOW_PERCENT) & " no_visit=" & integer'image(G_NO_VISIT_PERCENT)
      & " seed=" & integer'image(G_SEED) & " admitted=" & integer'image(admitted)
      & " missed=" & integer'image(missed) & " above=" & integer'image(above)
      & " refused=" & integer'image(refused) & " flags=" & to_string(flags);
    check(checks, admitted > G_STEPS / 100, "IT-19", "traffic was generated");
    if G_RESERVATION and G_FOLLOW_PERCENT = 100 and G_NO_VISIT_PERCENT = 0 then
      check(checks, missed = 0 and above = 0, "IT-19", "every obedient driver found a place");
    end if;

    check(checks, not G_FORCE_FAIL, "FORCED", "intentional failure");
    report_pass("tb_traffic", checks);
    stop;
    wait;
  end process p_main;
end architecture sim;
