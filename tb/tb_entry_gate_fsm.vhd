-- UT-ENT: yönlendirilmiş senaryolar, ardından rastgele sensörler, acil durum ve yer değişimleri.
-- Bir izleyici güvenlik özelliklerini her clock'ta yalnızca portlardan denetler.

library ieee;
use ieee.std_logic_1164.all;
use ieee.math_real.all;

library std;
use std.env.all;

use work.tb_support_pkg.all;

entity tb_entry_gate_fsm is
  generic (
    G_HOLD       : integer  := 5;
    G_TRAVEL     : integer  := 4;
    G_TICK_DIV   : positive := 1;      -- tick başına clock sayısı
    G_SEED       : positive := 1;
    G_FORCE_FAIL : boolean  := false
  );
end entity tb_entry_gate_fsm;

architecture sim of tb_entry_gate_fsm is
  constant C_PERIOD : time := 1 ms;

  type t_phase is (PH_RESET, PH_NORMAL, PH_DENIED, PH_SPACE_FREED, PH_REOPEN, PH_FULL_WHILE_OPEN,
                   PH_EMERGENCY, PH_WRONG_WAY, PH_OTHER, PH_RANDOM);
  signal phase : t_phase := PH_RESET;

  signal clk       : std_logic := '0';
  signal rst       : std_logic := '1';
  signal tick      : std_logic := '0';
  signal sensors   : std_logic_vector(1 downto 0) := "00";   -- A & B
  signal emergency : std_logic := '0';
  signal has_space : std_logic := '1';
  signal barrier_open, denied, admit, supervise_en : std_logic;
  signal admits    : natural := 0;                           -- izleyici yazar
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

  dut : entity work.entry_gate_fsm
    generic map (G_HOLD_OPEN_MS => G_HOLD, G_CLOSE_TRAVEL_MS => G_TRAVEL)
    port map (
      clk => clk, rst => rst, tick => tick, sensor_a => sensors(1), sensor_b => sensors(0),
      emergency => emergency, has_space => has_space, entry_barrier_open => barrier_open,
      entry_denied => denied, admit => admit, supervise_en => supervise_en);

  -- Değerleri her kenardan önce örnekler ve kenardan sonra neye izin verildiğini öngörür.
  p_monitor : process (clk)
    variable was_open, may_close, must_open, may_open, valid : boolean := false;
    variable clear, request, closed_arm : boolean;
    variable clear_ticks  : natural := 0;      -- bölge boşaldığından beri geçen tick
    variable travel_ticks : natural := 0;      -- komut kapalıya geçtiğinden beri geçen tick
    variable session_admits : natural := 0;    -- bölge son boşaldığından beri yapılan kabuller
    variable eligible     : boolean := false;  -- araç A'ya geldi ve ataması yok
    variable fresh        : boolean := false;  -- bölge önceki clock'ta boştu
  begin
    if rising_edge(clk) then
      clear   := sensors = "00";
      request := sensors = "10";
      if valid then
        assert not (was_open and barrier_open = '0' and not may_close)
          report "CHECK_FAILED UT-ENT-07: closed while occupied, in emergency or too early"
          severity error;
        assert not (must_open and barrier_open = '0')
          report "CHECK_FAILED UT-ENT-07: did not open" severity error;
        assert not (not was_open and barrier_open = '1' and not may_open)
          report "CHECK_FAILED UT-ENT-07: opened without a reason" severity error;
      end if;

      if rst = '1' then
        assert admit = '0' report "CHECK_FAILED UT-ENT-08: admit in reset" severity error;
        clear_ticks    := 0;
        travel_ticks   := 0;
        session_admits := 0;
        eligible       := false;
        may_close      := false;
        must_open      := true;
        may_open       := true;
      else
        if barrier_open = '1' then travel_ticks := 0; end if;
        closed_arm := barrier_open = '0' and travel_ticks >= G_TRAVEL;
        if clear then
          if tick = '1' and emergency = '0' then clear_ticks := clear_ticks + 1; end if;
          session_admits := 0;
          eligible       := false;
        else
          clear_ticks := 0;
          if fresh or closed_arm then              -- ilk desen karar verir
            eligible := request and session_admits = 0;
          end if;
        end if;
        if emergency = '1' then clear_ticks := 0; end if;

        if admit = '1' then
          assert request and has_space = '1' and session_admits = 0 and eligible
            report "CHECK_FAILED UT-ENT-08: wrong or repeated admission" severity error;
          session_admits := session_admits + 1;
          admits         <= admits + 1;
          eligible       := false;
        else
          assert not (request and has_space = '1' and eligible
                      and not (closed_arm and emergency = '1'))     -- bir clock sonra
            report "CHECK_FAILED UT-ENT-08: admission missing" severity error;
        end if;

        may_close := clear and emergency = '0' and clear_ticks >= G_HOLD;
        must_open := emergency = '1' or (request and has_space = '1')
                     or (not clear and not closed_arm);
        may_open  := must_open;
        if barrier_open = '0' and tick = '1' then travel_ticks := travel_ticks + 1; end if;
      end if;
      was_open := barrier_open = '1';
      fresh    := clear or rst = '1' or (closed_arm and emergency = '1');
      valid    := true;
    end if;
  end process p_monitor;

  p_main : process
    variable checks : natural := 0;
    variable seed1, seed2 : positive := G_SEED;
    variable r : real;
    variable before : natural;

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

    procedure expect(id : string; opened, refused : std_logic; new_admits : natural;
                     message : string) is
    begin
      check(checks, barrier_open = opened, id, message & ": barrier");
      check(checks, denied = refused, id, message & ": denied");
      check(checks, admits = before + new_admits, id, message & ": admissions, got "
            & integer'image(admits - before));
    end procedure expect;

    procedure start_phase(value : t_phase) is
    begin
      phase  <= value;
      before := admits;
      report "EVIDENCE " & t_phase'image(value) & " starts at " & time'image(now);
    end procedure start_phase;

    -- Tam bir bekleme ya da kapanma süresi için yeterli clock
    constant C_HOLD_CLOCKS   : positive := (G_HOLD + 1) * G_TICK_DIV + 2;
    constant C_TRAVEL_CLOCKS : positive := (G_TRAVEL + 1) * G_TICK_DIV + 2;

    procedure close_gate is
    begin
      sensors   <= "00";
      emergency <= '0';
      clocks(C_HOLD_CLOCKS + C_TRAVEL_CLOCKS);
      has_space <= '1';
      before := admits;
      check(checks, barrier_open = '0' and denied = '0', "UT-ENT-01", "gate is closed");
    end procedure close_gate;

    procedure wait_for_closing is
    begin
      sensors <= "00";
      wait until barrier_open = '0' for C_HOLD_CLOCKS * C_PERIOD;
      wait for C_PERIOD / 4;
      check(checks, barrier_open = '0', "UT-ENT-01", "closing starts after the hold time");
    end procedure wait_for_closing;

    type t_patterns is array (natural range <>) of std_logic_vector(1 downto 0);
    constant C_PATTERNS : t_patterns := ("00", "01", "10", "11");
    constant C_INVALID  : t_patterns := ("XX", "UU", "0X", "Z0");
  begin
    -- UT-ENT-06: aktif ve geçersiz sensörlerle reset
    clocks(2);
    start_phase(PH_RESET);
    for p in C_PATTERNS'range loop
      rst <= '1';
      apply(C_PATTERNS(p), 2);
      expect("UT-ENT-06", '1', '0', 0, "open in reset");
      rst <= '0';
      if C_PATTERNS(p) /= "00" then
        apply(C_PATTERNS(p), 3 * C_HOLD_CLOCKS);
        check(checks, barrier_open = '1', "UT-ENT-06", "stays open on an occupied zone");
      end if;
      close_gate;
    end loop;
    for p in C_INVALID'range loop
      rst <= '1';
      apply(C_INVALID(p), 2);
      rst <= '0';
      apply(C_INVALID(p), 3 * C_HOLD_CLOCKS);
      expect("UT-ENT-06", '1', '0', 0, "unknown sensor value counts as occupied");
      close_gate;
    end loop;

    start_phase(PH_NORMAL);
    apply("10");         expect("UT-ENT-01", '1', '0', 1, "request");
    check(checks, supervise_en = '1', "UT-ENT-01", "supervised while open");
    apply("11", 3 * C_HOLD_CLOCKS);                     -- sensör zaman aşımı başka bir yerde üretilir
    expect("UT-ENT-01", '1', '0', 1, "stays open on a waiting vehicle");
    apply("01");         expect("UT-ENT-01", '1', '0', 1, "vehicle leaves");
    wait_for_closing;
    clocks(C_TRAVEL_CLOCKS);
    expect("UT-ENT-01", '0', '0', 1, "closed again");

    start_phase(PH_DENIED);
    has_space <= '0';
    apply("10", 3 * C_HOLD_CLOCKS);
    expect("UT-ENT-02", '0', '1', 0, "refused when full");
    check(checks, supervise_en = '0', "UT-ENT-02", "waiting is not supervised");
    apply("00");         expect("UT-ENT-02", '0', '0', 0, "refused vehicle backs away");
    apply("10");         expect("UT-ENT-02", '0', '1', 0, "refused again");
    start_phase(PH_SPACE_FREED);
    has_space <= '1';
    clocks(2);           expect("UT-ENT-02", '1', '0', 1, "admitted when space appears");
    has_space <= '0';                                    -- bir kabul korunur
    clocks(2);           expect("UT-ENT-09", '1', '0', 1, "space lost after admission");
    close_gate;

    -- UT-ENT-03: yeniden açılma
    start_phase(PH_REOPEN);
    apply("10");
    apply("11");
    apply("01");
    apply("00", 2);
    apply("10", 2);      expect("UT-ENT-03", '1', '0', 2, "next vehicle during hold");
    wait_for_closing;
    apply("10", 1);      expect("UT-ENT-03", '1', '0', 3, "next vehicle during closing");
    wait_for_closing;
    apply("01", 1);      expect("UT-ENT-03", '1', '0', 3, "activity at B during closing");
    close_gate;

    -- UT-ENT-05: dolu, ama kol aşağıda değil
    start_phase(PH_FULL_WHILE_OPEN);
    apply("10");
    apply("11");
    apply("01");
    has_space <= '0';
    apply("00", 2);
    apply("10", 2 * C_HOLD_CLOCKS);
    expect("UT-ENT-05", '1', '1', 1, "stays open, sign refuses");
    has_space <= '1';
    clocks(1);           expect("UT-ENT-09", '1', '0', 2, "space appears while waiting at the open arm");
    wait_for_closing;
    has_space <= '0';
    apply("10", 1);      expect("UT-ENT-09", '1', '1', 2, "full while closing: reopens, sign refuses");
    apply("11");         expect("UT-ENT-05", '1', '0', 2, "drives in anyway: never closed on");
    close_gate;

    -- UT-ENT-04: her durumda acil durum
    start_phase(PH_EMERGENCY);
    has_space <= '0';
    emergency <= '1';
    clocks(1);           expect("UT-ENT-04", '1', '0', 0, "from closed");
    clocks(3 * C_HOLD_CLOCKS);
    expect("UT-ENT-04", '1', '0', 0, "open for the whole emergency");
    emergency <= '0';
    clocks(G_HOLD * G_TICK_DIV - G_TICK_DIV);
    expect("UT-ENT-04", '1', '0', 0, "full hold time after the emergency");
    close_gate;
    has_space <= '0';
    apply("10");         expect("UT-ENT-04", '0', '1', 0, "refused before the emergency");
    emergency <= '1';
    clocks(1);           expect("UT-ENT-04", '1', '0', 0, "from denied");
    emergency <= '0';
    clocks(1);           expect("UT-ENT-04", '1', '1', 0, "emergency over, vehicle still at A");
    close_gate;
    apply("10");
    emergency <= '1';
    clocks(1);           expect("UT-ENT-04", '1', '0', 1, "while open");
    apply("00", 2 * C_HOLD_CLOCKS);
    expect("UT-ENT-04", '1', '0', 1, "hold is stretched");
    apply("10");         expect("UT-ENT-04", '1', '0', 2, "vehicle in an emergency gets a floor");
    emergency <= '0';
    wait_for_closing;
    emergency <= '1';
    clocks(1);           expect("UT-ENT-04", '1', '0', 2, "from closing");
    close_gate;
    emergency <= '1';                                    -- acil durum ve istek birlikte
    apply("10", 1);      expect("UT-ENT-04", '1', '0', 0, "emergency first");
    clocks(1);           expect("UT-ENT-04", '1', '0', 1, "then the assignment");
    close_gate;

    -- UT-ENT-10: yanlış yön
    start_phase(PH_WRONG_WAY);
    apply("01", 3 * C_HOLD_CLOCKS);
    expect("UT-ENT-10", '0', '0', 0, "closed arm stays closed for a vehicle at B");
    close_gate;
    apply("10");
    wait_for_closing;
    apply("01", 2);
    apply("11", 2);
    apply("10", 2);      expect("UT-ENT-10", '1', '0', 1, "no assignment for a leaving vehicle");
    close_gate;

    -- UT-ENT-11: vazgeçilmiş yaklaşma
    start_phase(PH_OTHER);
    apply("10", 2);
    wait_for_closing;
    clocks(C_TRAVEL_CLOCKS);
    expect("UT-ENT-11", '0', '0', 1, "closes after an aborted approach");
    -- Kapanma sırasında reset
    apply("10", 2);
    wait_for_closing;
    rst <= '1';
    clocks(1);           expect("UT-ENT-06", '1', '0', 2, "reset during closing");
    rst <= '0';
    close_gate;

    -- UT-ENT-12: araç B sensörü üzerinden ayrıldıktan sonra tam bekleme süresi. Araç orada
    -- tek ve çift sayıda clock boyunca kalır.
    if G_TICK_DIV = 1 then
      for stay in 3 to 4 loop
        apply("10");
        apply("11");
        apply("01", stay);
        apply("00", G_HOLD);
        check(checks, barrier_open = '1', "UT-ENT-12", "open until the hold time is over");
        clocks(1);
        check(checks, barrier_open = '0', "UT-ENT-12", "closes exactly after the hold time");
        close_gate;
      end loop;
    end if;

    -- Rastgele uyarım altında UT-ENT-07 ve -08, imkânsız sensör sıçramaları dahil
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
      if r < 0.05 then has_space <= not has_space; end if;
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
    check(checks, admits > before + 100, "UT-ENT-08", "random run contains admissions");

    check(checks, not G_FORCE_FAIL, "FORCED", "intentional failure");
    report_pass("tb_entry_gate_fsm", checks);
    stop;
    wait;
  end process p_main;
end architecture sim;
