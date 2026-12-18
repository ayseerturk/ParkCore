-- UT-FLT: altı hatanın her kombinasyonu, tutma, onaylama ve reset.
-- Bayrak konumları paketten alınmaz, INTERFACE_SPECIFICATION.md'deki gibi yazılır;
-- böylece değişen bir konum fark edilir.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library std;
use std.env.all;

use work.tb_support_pkg.all;

entity tb_fault_manager is
  generic (
    G_FLOORS     : integer := 3;
    G_FORCE_FAIL : boolean := false
  );
end entity tb_fault_manager;

architecture sim of tb_fault_manager is
  constant C_PERIOD : time := 10 ns;

  type t_phase is (PH_RESET, PH_SOURCES, PH_SIMULTANEOUS, PH_ACKNOWLEDGE, PH_COMBINATIONS);
  signal phase : t_phase := PH_RESET;

  signal clk : std_logic := '0';
  signal rst : std_logic := '1';
  signal ack : std_logic := '0';
  signal seq_fault, timeout : std_logic_vector(G_FLOORS + 1 downto 0) := (others => '0');
  signal entry_ba, exit_ba  : std_logic := '0';
  signal count_valid        : std_logic := '1';
  signal over_capacity, transit_error : std_logic := '0';
  signal alarm : std_logic;
  signal flags : std_logic_vector(5 downto 0);
begin
  clk <= not clk after C_PERIOD / 2;

  dut : entity work.fault_manager
    generic map (G_FLOORS => G_FLOORS)
    port map (
      clk => clk, rst => rst, alarm_ack => ack, seq_fault => seq_fault, timeout => timeout,
      entry_pass_ba => entry_ba, exit_pass_ba => exit_ba, count_valid => count_valid,
      over_capacity => over_capacity, transit_error => transit_error,
      alarm => alarm, fault_flags => flags);

  p_main : process
    variable checks : natural := 0;
    variable pair   : natural := 0;

    procedure clocks(count : positive := 1) is
    begin
      for i in 1 to count loop
        wait until rising_edge(clk);
      end loop;
      wait for C_PERIOD / 4;
    end procedure clocks;

    procedure expect(id : string; value : std_logic_vector(5 downto 0); message : string) is
    begin
      check(checks, flags = value, id, message & ": flags");
      check(checks, (alarm = '1') = (value /= "000000"), id, message & ": alarm");
    end procedure expect;

    -- TRANSIT, WRONG_WAY, OVER_CAPACITY, COUNT_INTEGRITY, TIMEOUT, SEQUENCE
    procedure drive(value : std_logic_vector(5 downto 0)) is
    begin
      seq_fault       <= (others => '0');
      timeout         <= (others => '0');
      seq_fault(pair) <= value(0);
      timeout(pair)   <= value(1);
      count_valid     <= not value(2);
      over_capacity   <= value(3);
      entry_ba        <= value(4);
      exit_ba         <= '0';
      transit_error   <= value(5);
    end procedure drive;

    procedure restart is
    begin
      drive("000000");
      ack <= '0';
      rst <= '1';
      clocks(1);
      rst <= '0';
    end procedure restart;

    procedure start_phase(value : t_phase) is
    begin
      phase <= value;
      report "EVIDENCE " & t_phase'image(value) & " starts at " & time'image(now);
    end procedure start_phase;
    variable first, second : std_logic_vector(5 downto 0);
  begin
    start_phase(PH_RESET);
    drive("111111");
    clocks(2);              expect("UT-FLT-02", "000000", "reset dominates all faults");
    restart;
    clocks(3);              expect("UT-FLT-02", "000000", "no fault, no alarm");

    -- UT-FLT-03: her sensör çifti ve iki kapı da kendi bayrağına ulaşır
    start_phase(PH_SOURCES);
    for n in 0 to G_FLOORS + 1 loop
      pair := n;
      restart;
      drive("000001"); clocks(1); drive("000000"); clocks(3);
      expect("UT-FLT-03", "000001", "one-clock sequence fault is latched");
      restart;
      drive("000010"); clocks(1); drive("000000"); clocks(3);
      expect("UT-FLT-03", "000010", "timeout is latched");
    end loop;
    restart;
    entry_ba <= '1'; clocks(1); entry_ba <= '0'; clocks(1);
    expect("UT-FLT-03", "010000", "wrong way at the entry");
    restart;
    exit_ba <= '1';  clocks(1); exit_ba <= '0';  clocks(1);
    expect("UT-FLT-03", "010000", "wrong way at the exit");

    start_phase(PH_SIMULTANEOUS);
    pair := 0;
    restart;
    clocks(2);
    drive("010111"); clocks(1); drive("000100"); clocks(2);
    expect("UT-FLT-01", "010111", "four faults in one clock");
    drive("101100"); clocks(1);
    expect("UT-FLT-01", "111111", "two more faults are added");

    -- UT-FLT-04: onaylama
    start_phase(PH_ACKNOWLEDGE);
    ack <= '1';      clocks(1);
    expect("UT-FLT-04", "101100", "present faults cannot be acknowledged");
    drive("000100"); clocks(1);
    expect("UT-FLT-04", "000100", "only lost integrity remains");
    drive("000101"); clocks(1); drive("000100"); ack <= '0'; clocks(2);
    expect("UT-FLT-04", "000101", "new fault in the acknowledge clock is kept");
    ack <= '1';      clocks(5);
    expect("UT-FLT-04", "000100", "integrity loss survives every acknowledge");
    restart;
    clocks(2);       expect("UT-FLT-02", "000000", "reset clears everything");

    -- UT-FLT-01: her kombinasyon, ardından her ikinci kombinasyon
    start_phase(PH_COMBINATIONS);
    for a in 0 to 63 loop
      for b in 0 to 63 loop
        first  := std_logic_vector(to_unsigned(a, 6));
        second := std_logic_vector(to_unsigned(b, 6));
        restart;
        drive(first);    clocks(1);
        expect("UT-FLT-01", first, "first combination");
        drive(second);   clocks(1);
        for i in 0 to 5 loop
          assert (flags(i) = '1') = (first(i) = '1' or second(i) = '1')
            report "CHECK_FAILED UT-FLT-01: fault lost or invented" severity error;
        end loop;
        ack <= '1';      clocks(1);
        expect("UT-FLT-04", second, "acknowledge keeps present faults");
      end loop;
    end loop;

    check(checks, not G_FORCE_FAIL, "FORCED", "intentional failure");
    report_pass("tb_fault_manager", checks);
    stop;
    wait;
  end process p_main;
end architecture sim;
