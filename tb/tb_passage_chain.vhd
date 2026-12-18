-- UT-CHN: son tasarımdaki gibi bağlanmış tick_generator, input_conditioner ve passage_fsm;
-- clock ile hizalı olmayan, sıçrayan ham sensörlerle sürülür.
-- Bu testin dalga biçimi PK-006 için rapor kanıtıdır.

library ieee;
use ieee.std_logic_1164.all;

library std;
use std.env.all;

use work.tb_support_pkg.all;

entity tb_passage_chain is
  generic (
    G_FORCE_FAIL : boolean := false
  );
end entity tb_passage_chain;

architecture sim of tb_passage_chain is
  constant C_CLK_HZ     : positive := 4000;
  constant C_PERIOD     : time     := 1 sec / C_CLK_HZ;
  constant C_FILTER_MS  : positive := 4;
  constant C_TIMEOUT_MS : positive := 60;
  constant C_SETTLE     : time     := C_FILTER_MS * 1 ms + 5 * C_PERIOD;

  constant SENSOR_A : natural := 1;   -- raw ve clean içindeki bit konumları
  constant SENSOR_B : natural := 0;

  type t_phase is (PH_RESET_OCCUPIED, PH_RESYNC, PH_FORWARD, PH_REVERSE, PH_ABORT,
                   PH_LATE_REVERSAL, PH_TIMEOUT, PH_SEQ_FAULT, PH_RESET_MID, PH_DONE);

  signal phase : t_phase   := PH_RESET_OCCUPIED;   -- dalga biçimi için etiket
  signal clk   : std_logic := '0';
  signal rst   : std_logic := '1';
  signal tick  : std_logic;
  signal raw   : std_logic_vector(1 downto 0) := "10";   -- A & B
  signal clean : std_logic_vector(1 downto 0);
  signal pass_ab, pass_ba, seq_fault, timeout : std_logic;
  signal count_ab, count_ba, count_fault      : natural := 0;
begin
  clk <= not clk after C_PERIOD / 2;

  ticks : entity work.tick_generator
    generic map (G_CLK_HZ => C_CLK_HZ)
    port map (clk => clk, rst => rst, tick => tick);

  conditioner : entity work.input_conditioner
    generic map (G_WIDTH => 2, G_FILTER_MS => C_FILTER_MS, G_RESET_VALUE => '1')
    port map (clk => clk, rst => rst, tick => tick, async_in => raw, sync_out => clean);

  passage : entity work.passage_fsm
    generic map (G_TIMEOUT_MS => C_TIMEOUT_MS)
    port map (
      clk => clk, rst => rst, tick => tick,
      sensor_a => clean(SENSOR_A), sensor_b => clean(SENSOR_B), supervise_en => '1',
      pass_ab => pass_ab, pass_ba => pass_ba, seq_fault => seq_fault, timeout => timeout);

  p_monitor : process (clk)
  begin
    if rising_edge(clk) then
      if pass_ab = '1'   then count_ab    <= count_ab + 1;    end if;
      if pass_ba = '1'   then count_ba    <= count_ba + 1;    end if;
      if seq_fault = '1' then count_fault <= count_fault + 1; end if;
    end if;
  end process p_monitor;

  p_main : process
    variable checks : natural := 0;

    -- Bir sensörü kontak sıçramasıyla değiştirir, sonra sabit tutar.
    procedure move(index : natural; value : std_logic; hold : time := 12 ms) is
    begin
      for i in 1 to 3 loop
        raw(index) <= value;
        wait for 310 us;
        raw(index) <= not value;
        wait for 170 us;
      end loop;
      raw(index) <= value;
      wait for hold;
    end procedure move;

    procedure start_phase(value : t_phase) is
    begin
      phase <= value;
      report "EVIDENCE " & t_phase'image(value) & " starts at " & time'image(now);
      wait for 2 ms;
    end procedure start_phase;

    procedure expect(id : string; ab, ba, faults : natural) is
    begin
      wait for C_SETTLE;
      check(checks, count_ab = ab, id, "A-to-B total, got " & integer'image(count_ab));
      check(checks, count_ba = ba, id, "B-to-A total, got " & integer'image(count_ba));
      check(checks, count_fault = faults, id, "fault total, got " & integer'image(count_fault));
    end procedure expect;

    procedure drive_forward is
    begin
      move(SENSOR_A, '1');
      move(SENSOR_B, '1');
      move(SENSOR_A, '0');
      move(SENSOR_B, '0');
    end procedure drive_forward;
  begin
    -- Reset sırasında ve sonrasında bir araç A sensörünü zaten örtüyor.
    start_phase(PH_RESET_OCCUPIED);
    wait for 5 ms;
    check(checks, clean = "11", "UT-CHN-01", "sensors read occupied in reset");
    rst <= '0';
    start_phase(PH_RESYNC);
    move(SENSOR_B, '1');
    move(SENSOR_A, '0');
    move(SENSOR_B, '0');
    expect("UT-CHN-01", 0, 0, 0);     -- giriş gibi görünür, geliş yönü bilinmiyor: sayılmaz

    start_phase(PH_FORWARD);
    drive_forward;
    expect("UT-CHN-02", 1, 0, 0);

    start_phase(PH_REVERSE);
    move(SENSOR_B, '1');
    move(SENSOR_A, '1');
    move(SENSOR_B, '0');
    move(SENSOR_A, '0');
    expect("UT-CHN-02", 1, 1, 0);

    start_phase(PH_ABORT);
    move(SENSOR_A, '1');
    move(SENSOR_B, '1');
    move(SENSOR_B, '0');
    move(SENSOR_A, '0');
    expect("UT-CHN-03", 1, 1, 0);

    start_phase(PH_LATE_REVERSAL);
    move(SENSOR_A, '1');
    move(SENSOR_B, '1');
    move(SENSOR_A, '0');
    move(SENSOR_A, '1');
    move(SENSOR_B, '0');
    move(SENSOR_A, '0');
    expect("UT-CHN-03", 1, 1, 0);

    start_phase(PH_TIMEOUT);
    move(SENSOR_A, '1');
    move(SENSOR_B, '1', hold => 40 ms);
    check(checks, timeout = '0', "UT-CHN-04", "no timeout yet");
    wait for 40 ms;
    check(checks, timeout = '1', "UT-CHN-04", "timeout while stalled");
    move(SENSOR_A, '0');
    check(checks, timeout = '0', "UT-CHN-04", "timeout ends with progress");
    move(SENSOR_B, '0');
    expect("UT-CHN-04", 2, 1, 0);     -- yavaş araç yine de sayılır

    start_phase(PH_SEQ_FAULT);
    raw <= "11";
    wait for 12 ms;
    raw <= "00";
    expect("UT-CHN-05", 2, 1, 1);

    start_phase(PH_RESET_MID);
    move(SENSOR_A, '1');
    move(SENSOR_B, '1');
    move(SENSOR_A, '0');
    rst <= '1';
    wait for 3 ms;
    rst <= '0';
    wait for 12 ms;
    move(SENSOR_B, '0');
    expect("UT-CHN-06", 2, 1, 1);     -- reset'e yakalanan araç sayılmaz
    drive_forward;
    expect("UT-CHN-06", 3, 1, 1);     -- sonrasında normal çalışma

    start_phase(PH_DONE);
    check(checks, not G_FORCE_FAIL, "FORCED", "intentional failure");
    report_pass("tb_passage_chain", checks);
    stop;
    wait;
  end process p_main;
end architecture sim;
