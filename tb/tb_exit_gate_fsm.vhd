-- UT-EXT: yönlendirilmiş senaryolar, ardından güvenlik izleyicisiyle rastgele uyarım.
-- Çıkış kapısının yanında has_space = 0 (garaj dolu) ile bir giriş kapısı çalışır;
-- böylece çıkış denetiminin giriş tarafına bağlı olmadığı gösterilir.

library ieee;
use ieee.std_logic_1164.all;
use ieee.math_real.all;

library std;
use std.env.all;

use work.tb_support_pkg.all;

entity tb_exit_gate_fsm is
  generic (
    G_HOLD       : integer  := 5;
    G_TRAVEL     : integer  := 4;
    G_TICK_DIV   : positive := 1;      -- tick başına clock sayısı
    G_SEED       : positive := 1;
    G_FORCE_FAIL : boolean  := false
  );
end entity tb_exit_gate_fsm;

architecture sim of tb_exit_gate_fsm is
  constant C_PERIOD : time := 1 ms;

  type t_phase is (PH_RESET, PH_NORMAL, PH_EXIT_WHILE_FULL, PH_REOPEN, PH_EMERGENCY,
                   PH_WRONG_WAY, PH_RANDOM);
  signal phase : t_phase := PH_RESET;

  signal clk           : std_logic := '0';
  signal rst           : std_logic := '1';
  signal tick          : std_logic := '0';
  signal sensors       : std_logic_vector(1 downto 0) := "00";   -- A (iç taraf) & B (dış taraf)
  signal entry_sensors : std_logic_vector(1 downto 0) := "00";
  signal emergency     : std_logic := '0';
  signal barrier_open  : std_logic;
  signal entry_open, entry_denied : std_logic;
  signal openings      : natural := 0;                           -- izleyici yazar
begin
  clk <= not clk after C_PERIOD / 2;

  p_tick : process (clk)
    variable count : natural := 0;
  begin
    if rising_edge(clk) then
      count := (count + 1) mod G_TICK_DIV;
      if count = 0 then tick <= '1'; else tick <= '0'; end if;
    end if;
  end process p_tick;

  dut : entity work.exit_gate_fsm
    generic map (G_HOLD_OPEN_MS => G_HOLD, G_CLOSE_TRAVEL_MS => G_TRAVEL)
    port map (clk => clk, rst => rst, tick => tick, sensor_a => sensors(1),
              sensor_b => sensors(0), emergency => emergency, exit_barrier_open => barrier_open);

  entry_side : entity work.entry_gate_fsm
    generic map (G_HOLD_OPEN_MS => G_HOLD, G_CLOSE_TRAVEL_MS => G_TRAVEL)
    port map (clk => clk, rst => rst, tick => tick, sensor_a => entry_sensors(1),
              sensor_b => entry_sensors(0), emergency => emergency, has_space => '0',
              entry_barrier_open => entry_open, entry_denied => entry_denied,
              admit => open, supervise_en => open);

  -- Değerleri her kenardan önce örnekler ve kenardan sonra neye izin verildiğini öngörür.
  p_monitor : process (clk)
    variable was_open, may_close, must_open, valid : boolean := false;
    variable clear, closed_arm : boolean;
    variable clear_ticks, travel_ticks : natural := 0;
  begin
    if rising_edge(clk) then
      clear := sensors = "00";
      if valid then
        assert not (was_open and barrier_open = '0' and not may_close)
          report "CHECK_FAILED UT-EXT-04: closed while occupied, in emergency or too early"
          severity error;
        assert not (must_open and barrier_open = '0')
          report "CHECK_FAILED UT-EXT-04: did not open" severity error;
        assert not (not was_open and barrier_open = '1' and not must_open)
          report "CHECK_FAILED UT-EXT-04: opened without a reason" severity error;
        if not was_open and barrier_open = '1' then openings <= openings + 1; end if;
      end if;

      if rst = '1' then
        clear_ticks  := 0;
        travel_ticks := 0;
        may_close    := false;
        must_open    := true;
      else
        if barrier_open = '1' then travel_ticks := 0; end if;
        closed_arm := barrier_open = '0' and travel_ticks >= G_TRAVEL;
        if not clear or emergency = '1' then
          clear_ticks := 0;
        elsif tick = '1' then
          clear_ticks := clear_ticks + 1;
        end if;
        may_close := clear and emergency = '0' and clear_ticks >= G_HOLD;
        must_open := emergency = '1' or sensors = "10" or (not clear and not closed_arm);
        if barrier_open = '0' and tick = '1' then travel_ticks := travel_ticks + 1; end if;
      end if;
      was_open := barrier_open = '1';
      valid    := true;
    end if;
  end process p_monitor;

  p_main : process
    variable checks : natural := 0;
    variable seed1, seed2 : positive := G_SEED;
    variable r : real;
    constant C_HOLD_CLOCKS   : positive := (G_HOLD + 1) * G_TICK_DIV + 2;
    constant C_TRAVEL_CLOCKS : positive := (G_TRAVEL + 1) * G_TICK_DIV + 2;

    procedure clocks(count : natural := 1) is
    begin
      for i in 1 to count loop
        wait until rising_edge(clk);
      end loop;
      wait for C_PERIOD / 4;
    end procedure clocks;

    procedure apply(value : std_logic_vector(1 downto 0); count : positive := 3) is
    begin
      sensors <= value;
      clocks(count);
    end procedure apply;

    procedure expect(id : string; opened : std_logic; message : string) is
    begin
      check(checks, barrier_open = opened, id, message);
    end procedure expect;

    procedure close_gate is
    begin
      sensors       <= "00";
      entry_sensors <= "00";
      emergency     <= '0';
      clocks(C_HOLD_CLOCKS + C_TRAVEL_CLOCKS);
      expect("UT-EXT-01", '0', "gate is closed");
    end procedure close_gate;

    procedure wait_for_closing is
    begin
      sensors <= "00";
      wait until barrier_open = '0' for C_HOLD_CLOCKS * C_PERIOD;
      wait for C_PERIOD / 4;
      expect("UT-EXT-01", '0', "closing starts after the hold time");
    end procedure wait_for_closing;

    procedure start_phase(value : t_phase) is
    begin
      phase <= value;
      report "EVIDENCE " & t_phase'image(value) & " starts at " & time'image(now);
    end procedure start_phase;

    type t_patterns is array (natural range <>) of std_logic_vector(1 downto 0);
    constant C_OCCUPIED : t_patterns := ("01", "10", "11", "XX", "UU", "0X", "Z0");
  begin
    -- UT-EXT-03: aktif ve geçersiz sensörlerle reset
    clocks(2);
    start_phase(PH_RESET);
    expect("UT-EXT-03", '1', "open in reset");
    rst <= '0';
    close_gate;
    for p in C_OCCUPIED'range loop
      rst <= '1';
      apply(C_OCCUPIED(p), 1);
      expect("UT-EXT-03", '1', "reset opens from closed");
      rst <= '0';
      apply(C_OCCUPIED(p), 3 * C_HOLD_CLOCKS);
      expect("UT-EXT-03", '1', "stays open until the zone is known to be clear");
      close_gate;
    end loop;

    start_phase(PH_NORMAL);
    apply("10", 1);      expect("UT-EXT-01", '1', "opens on request");
    apply("11", 3 * C_HOLD_CLOCKS);
    expect("UT-EXT-01", '1', "stays open on a waiting vehicle");
    apply("01");         expect("UT-EXT-01", '1', "vehicle leaves");
    wait_for_closing;
    close_gate;

    -- UT-EXT-05: garaj dolu, giriş reddedildi, iki kapıda da araç var
    start_phase(PH_EXIT_WHILE_FULL);
    entry_sensors <= "10";
    clocks(3);
    check(checks, entry_denied = '1' and entry_open = '0', "UT-EXT-05", "entry is refused");
    expect("UT-EXT-05", '0', "exit still closed");
    apply("10", 1);      expect("UT-EXT-05", '1', "exit opens although the garage is full");
    check(checks, entry_denied = '1' and entry_open = '0', "UT-EXT-05", "entry still refused");
    apply("11");
    apply("01");
    entry_sensors <= "00";                              -- iki kapıda da hareket
    wait_for_closing;
    close_gate;

    start_phase(PH_REOPEN);
    apply("10");
    wait_for_closing;
    apply("10", 1);      expect("UT-EXT-01", '1', "next vehicle during closing");
    wait_for_closing;
    apply("01", 1);      expect("UT-EXT-01", '1', "activity at B during closing");
    apply("00", 2);
    apply("10", 2);      expect("UT-EXT-01", '1', "next vehicle during hold");
    close_gate;

    start_phase(PH_EMERGENCY);
    emergency <= '1';
    clocks(1);           expect("UT-EXT-02", '1', "from closed");
    clocks(3 * C_HOLD_CLOCKS);
    expect("UT-EXT-02", '1', "open for the whole emergency");
    apply("10");
    apply("11");
    apply("01");
    apply("00", 2 * C_HOLD_CLOCKS);
    expect("UT-EXT-02", '1', "still open after a vehicle");
    emergency <= '0';
    wait_for_closing;
    emergency <= '1';
    clocks(1);           expect("UT-EXT-02", '1', "from closing");
    apply("11");
    emergency <= '0';
    clocks(3 * C_HOLD_CLOCKS);
    expect("UT-EXT-02", '1', "emergency over, zone still occupied");
    close_gate;

    -- UT-EXT-06: yanlış yön
    start_phase(PH_WRONG_WAY);
    apply("01", 3 * C_HOLD_CLOCKS);
    expect("UT-EXT-06", '0', "closed arm stays closed for a vehicle outside");
    close_gate;
    apply("10");
    apply("00", 2);
    apply("01");
    apply("11", 3 * C_HOLD_CLOCKS);
    expect("UT-EXT-06", '1', "never closes on a vehicle coming in");
    close_gate;

    -- UT-EXT-07: araç B sensörü üzerinden ayrıldıktan sonra tam bekleme süresi. Araç orada
    -- tek ve çift sayıda clock boyunca kalır.
    if G_TICK_DIV = 1 then
      for stay in 3 to 4 loop
        apply("10");
        apply("11");
        apply("01", stay);
        apply("00", G_HOLD);
        expect("UT-EXT-07", '1', "open until the hold time is over");
        clocks(1);
        expect("UT-EXT-07", '0', "closes exactly after the hold time");
        close_gate;
      end loop;
    end if;

    -- Rastgele uyarım altında UT-EXT-04, imkânsız sensör sıçramaları dahil
    start_phase(PH_RANDOM);
    for i in 1 to 40000 loop
      uniform(seed1, seed2, r);
      if r < 0.10 then
        sensors(1) <= not sensors(1);
      elsif r < 0.20 then
        sensors(0) <= not sensors(0);
      elsif r < 0.22 then
        sensors <= not sensors;
      elsif r < 0.27 then
        sensors <= "00";
      end if;
      uniform(seed1, seed2, r);
      if r < 0.3 then entry_sensors <= not entry_sensors; end if;
      uniform(seed1, seed2, r);
      if r < 0.01 then emergency <= '1'; elsif r < 0.06 then emergency <= '0'; end if;
      uniform(seed1, seed2, r);
      if r < 0.002 then rst <= '1'; else rst <= '0'; end if;
      if i mod 50 = 0 then                               -- kapının bazen kapanmasına izin ver
        sensors   <= "00";
        emergency <= '0';
        rst       <= '0';
        uniform(seed1, seed2, r);
        clocks(1 + integer(floor(r * real(C_HOLD_CLOCKS + C_TRAVEL_CLOCKS))));
      else
        clocks(1);
      end if;
    end loop;
    check(checks, openings > 100, "UT-EXT-04", "random run contains openings");

    check(checks, not G_FORCE_FAIL, "FORCED", "intentional failure");
    report_pass("tb_exit_gate_fsm", checks);
    stop;
    wait;
  end process p_main;
end architecture sim;
