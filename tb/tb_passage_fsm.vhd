-- UT-PAS: yönlendirilmiş senaryolar ve rastgele hareket eden fiziksel bir araç modeli.
-- Beklenen sonuçlar yazılı senaryodan ya da aracın konumundan gelir; hiçbir zaman
-- DUT'un geçiş tablosunun bir kopyasından gelmez.

library ieee;
use ieee.std_logic_1164.all;
use ieee.math_real.all;

library std;
use std.env.all;

use work.tb_support_pkg.all;

entity tb_passage_fsm is
  generic (
    G_SEED       : positive := 1;
    G_FORCE_FAIL : boolean  := false
  );
end entity tb_passage_fsm;

architecture sim of tb_passage_fsm is
  constant C_PERIOD     : time     := 1 ms;   -- 1 kHz clock: 1 tick = 1 clock
  constant C_TIMEOUT_MS : positive := 12;

  signal clk          : std_logic := '0';
  signal rst          : std_logic := '1';
  signal sensors      : std_logic_vector(1 downto 0) := "00";   -- A & B
  signal supervise_en : std_logic := '1';
  signal pass_ab, pass_ba, seq_fault, timeout : std_logic;

  -- Yalnızca izleyici yazar
  signal count_ab, count_ba, count_fault : natural := 0;

  type t_path is array (natural range <>) of std_logic_vector(1 downto 0);
  type t_pattern is array (0 to 3) of std_logic_vector(1 downto 0);
  constant C_PATTERNS : t_pattern := ("00", "01", "10", "11");
begin
  clk <= not clk after C_PERIOD / 2;

  dut : entity work.passage_fsm
    generic map (G_TIMEOUT_MS => C_TIMEOUT_MS)
    port map (
      clk => clk, rst => rst, tick => '1',
      sensor_a => sensors(1), sensor_b => sensors(0), supervise_en => supervise_en,
      pass_ab => pass_ab, pass_ba => pass_ba, seq_fault => seq_fault, timeout => timeout);

  -- Gerçek tüketici gibi örnekler: her clock kenarından önce var olan değer.
  p_monitor : process (clk)
    variable previous : std_logic_vector(2 downto 0) := "000";
  begin
    if rising_edge(clk) then
      if pass_ab = '1'   then count_ab    <= count_ab + 1;    end if;
      if pass_ba = '1'   then count_ba    <= count_ba + 1;    end if;
      if seq_fault = '1' then count_fault <= count_fault + 1; end if;
      assert not (pass_ab = '1' and pass_ba = '1')
        report "CHECK_FAILED UT-PAS-09: both directions at once" severity error;
      assert ((pass_ab & pass_ba & seq_fault) and previous) = "000"
        report "CHECK_FAILED UT-PAS-09: event longer than one clock" severity error;
      previous := pass_ab & pass_ba & seq_fault;
    end if;
  end process p_monitor;

  -- Her geçiş darbesinin gerçek genişliğini ölçer.
  p_width : process
    variable start : time;
  begin
    wait until pass_ab = '1' or pass_ba = '1';
    start := now;
    wait until pass_ab = '0' and pass_ba = '0';
    assert now - start = C_PERIOD
      report "CHECK_FAILED UT-PAS-09: pulse width " & time'image(now - start) severity error;
  end process p_width;

  p_main : process
    variable checks : natural := 0;
    variable ref_ab, ref_ba, ref_fault : natural := 0;
    variable seed1, seed2 : positive := G_SEED;

    procedure apply(value : std_logic_vector(1 downto 0); clocks : positive := 1) is
    begin
      sensors <= value;
      for i in 1 to clocks loop
        wait until rising_edge(clk);
      end loop;
    end procedure apply;

    procedure drive(path : t_path; clocks : positive := 1) is
    begin
      for i in path'range loop
        apply(path(i), clocks);
      end loop;
    end procedure drive;

    -- Elle yazılmış beklentiyi ekler ve toplamları karşılaştırır.
    procedure expect(id : string; ab, ba, faults : natural) is
    begin
      wait until rising_edge(clk);
      wait for C_PERIOD / 4;
      ref_ab    := ref_ab + ab;
      ref_ba    := ref_ba + ba;
      ref_fault := ref_fault + faults;
      check(checks, count_ab = ref_ab, id, "A-to-B: expected " & integer'image(ref_ab)
            & ", got " & integer'image(count_ab));
      check(checks, count_ba = ref_ba, id, "B-to-A: expected " & integer'image(ref_ba)
            & ", got " & integer'image(count_ba));
      check(checks, count_fault = ref_fault, id, "faults: expected " & integer'image(ref_fault)
            & ", got " & integer'image(count_fault));
      wait until rising_edge(clk);
    end procedure expect;

    -- Duraklamış bir konuma girer ve zaman aşımının tam anını denetler.
    procedure check_stall(path : t_path) is
    begin
      drive(path);
      for i in 1 to C_TIMEOUT_MS - 1 loop
        wait until rising_edge(clk);
      end loop;
      wait for C_PERIOD / 4;
      check(checks, timeout = '0', "UT-PAS-06", "no timeout before the limit");
      wait until rising_edge(clk);
      wait for C_PERIOD / 4;
      check(checks, timeout = '1', "UT-PAS-06", "timeout at the limit");
      for i in 1 to 20 loop
        wait until rising_edge(clk);
      end loop;
      wait for C_PERIOD / 4;
      check(checks, timeout = '1', "UT-PAS-06", "timeout stays while stalled");
      wait until rising_edge(clk);
    end procedure check_stall;

    -- Rijit bir araç her clock'ta en fazla bir birim rastgele hareket eder. A sensörü
    -- 0 konumunda, B sensörü spacing konumundadır. Aracın tamamı bölgenin bir tarafından
    -- diğerine geçtiğinde bir geçiş beklenir.
    procedure random_vehicle(spacing, length, moves : positive) is
      constant C_LOW  : integer := -2;
      constant C_HIGH : integer := spacing + length + 2;
      variable front  : integer := C_LOW;      -- front-length+1 .. front aralığını örter
      variable side   : integer := -1;         -- -1 tamamen A tarafında, +1 tamamen B tarafında
      variable r      : real;
      variable ab, ba : natural := 0;

      impure function covered(position : integer) return std_logic is
      begin
        if position <= front and position > front - length then
          return '1';
        end if;
        return '0';
      end function covered;

      procedure move(step : integer) is
      begin
        front := front + step;
        if front < 0 and side = 1 then
          side := -1;
          ba   := ba + 1;
        elsif front - length >= spacing and side = -1 then
          side := 1;
          ab   := ab + 1;
        end if;
        apply(covered(0) & covered(spacing));
      end procedure move;
    begin
      for i in 1 to moves loop
        uniform(seed1, seed2, r);
        if r < 0.45 and front < C_HIGH then
          move(1);
        elsif r > 0.55 and front > C_LOW then
          move(-1);
        else
          move(0);
        end if;
      end loop;
      while front > C_LOW loop                 -- bölgeyi A tarafından terk et
        move(-1);
      end loop;
      report "random vehicle: spacing " & integer'image(spacing) & ", length "
        & integer'image(length) & ", A-to-B " & integer'image(ab)
        & ", B-to-A " & integer'image(ba);
      check(checks, ab > 0 and ba > 0, "UT-PAS-11", "random run contains both directions");
      expect("UT-PAS-11", ab, ba, 0);
    end procedure random_vehicle;
  begin
    apply("00", 3);
    rst <= '0';
    apply("00", 3);
    expect("UT-PAS-07", 0, 0, 0);

    -- UT-PAS-01: hızlı ve yavaş normal geçişler
    drive(("10", "11", "01", "00"));       expect("UT-PAS-01", 1, 0, 0);
    drive(("01", "11", "10", "00"));       expect("UT-PAS-01", 0, 1, 0);
    drive(("10", "11", "01", "00"), 7);    expect("UT-PAS-01", 1, 0, 0);
    drive(("01", "11", "10", "00"), 7);    expect("UT-PAS-01", 0, 1, 0);

    -- UT-PAS-02: her derinlikten vazgeçme
    drive(("10", "00"));                   expect("UT-PAS-02", 0, 0, 0);
    drive(("10", "11", "10", "00"));       expect("UT-PAS-02", 0, 0, 0);
    drive(("01", "00"));                   expect("UT-PAS-02", 0, 0, 0);
    drive(("01", "11", "01", "00"));       expect("UT-PAS-02", 0, 0, 0);

    -- UT-PAS-03: son sensörden geri dönüş
    drive(("10", "11", "01", "11", "10", "00"));   expect("UT-PAS-03", 0, 0, 0);
    drive(("01", "11", "10", "11", "01", "00"));   expect("UT-PAS-03", 0, 0, 0);

    -- UT-PAS-04: tereddüt, sonra tamamlama
    drive(("10", "11", "01", "11", "10", "11", "01", "00"));   expect("UT-PAS-04", 1, 0, 0);
    drive(("01", "11", "10", "11", "01", "11", "10", "00"));   expect("UT-PAS-04", 0, 1, 0);

    -- UT-PAS-05: yedi imkânsız değişimin hepsi. Her birinden sonraki kuyruk bir geçişin
    -- sonu gibi görünür ve yine de sayılmamalıdır.
    drive((0 => "11"));                drive(("01", "00"));        expect("UT-PAS-05", 0, 0, 1);
    drive(("10", "01"));               drive(("11", "01", "00"));  expect("UT-PAS-05", 0, 0, 1);
    drive(("10", "11", "00"));         apply("00", 2);             expect("UT-PAS-05", 0, 0, 1);
    drive(("10", "11", "01", "10"));   drive(("11", "01", "00"));  expect("UT-PAS-05", 0, 0, 1);
    drive(("01", "10"));               drive(("11", "10", "00"));  expect("UT-PAS-05", 0, 0, 1);
    drive(("01", "11", "00"));         apply("00", 2);             expect("UT-PAS-05", 0, 0, 1);
    drive(("01", "11", "10", "01"));   drive(("11", "10", "00"));  expect("UT-PAS-05", 0, 0, 1);
    drive(("10", "11", "01", "00"));                               expect("UT-PAS-05", 1, 0, 0);

    -- UT-PAS-06: dolu her konumda zaman aşımı, sonra normal tamamlama
    check_stall((0 => "10"));          drive(("11", "01", "00"));  expect("UT-PAS-06", 1, 0, 0);
    check_stall(("10", "11"));         drive(("01", "00"));        expect("UT-PAS-06", 1, 0, 0);
    check_stall(("10", "11", "01"));   drive((0 => "00"));         expect("UT-PAS-06", 1, 0, 0);
    check_stall((0 => "01"));          drive(("11", "10", "00"));  expect("UT-PAS-06", 0, 1, 0);
    check_stall(("01", "11"));         drive(("10", "00"));        expect("UT-PAS-06", 0, 1, 0);
    check_stall(("01", "11", "10"));   drive((0 => "00"));         expect("UT-PAS-06", 0, 1, 0);
    check_stall((0 => "11"));          drive(("01", "00"));        expect("UT-PAS-06", 0, 0, 1);
    check(checks, timeout = '0', "UT-PAS-06", "timeout ends when the zone clears");
    apply("00", 3 * C_TIMEOUT_MS);
    check(checks, timeout = '0', "UT-PAS-06", "an empty zone never times out");

    -- UT-PAS-10: bir araç reddedilip beklerken denetim kapalı
    supervise_en <= '0';
    apply("10", 3 * C_TIMEOUT_MS);
    check(checks, timeout = '0', "UT-PAS-10", "no timeout while waiting is allowed");
    supervise_en <= '1';
    apply("10", C_TIMEOUT_MS + 2);
    check(checks, timeout = '1', "UT-PAS-10", "timeout after supervision returns");
    drive(("11", "01", "00"));             expect("UT-PAS-10", 1, 0, 0);

    -- UT-PAS-13: zaman aşımı hiçbir zaman olay üretmez. Aynı araç zaman aşımından sonra
    -- geri çıkar; duraklama ne kadar uzun olursa olsun bir tamamlama bir kez sayılır.
    check_stall((0 => "10"));          drive((0 => "00"));               expect("UT-PAS-13", 0, 0, 0);
    check_stall(("10", "11"));         drive(("10", "00"));              expect("UT-PAS-13", 0, 0, 0);
    check_stall(("10", "11", "01"));   drive(("11", "10", "00"));        expect("UT-PAS-13", 0, 0, 0);
    check_stall(("01", "11", "10"));   drive(("11", "01", "00"));        expect("UT-PAS-13", 0, 0, 0);
    check_stall(("10", "11", "01"));   apply("01", 5 * C_TIMEOUT_MS);
    apply("00", 3 * C_TIMEOUT_MS);                                       expect("UT-PAS-13", 1, 0, 0);

    -- UT-PAS-07: dört konumda, her sensör deseniyle reset. Reset'ten sonraki desenler
    -- bir geçişin sonunu taklit eder.
    for depth in 0 to 3 loop
      for p in C_PATTERNS'range loop
        if depth >= 1 then apply("10"); end if;
        if depth >= 2 then apply("11"); end if;
        if depth >= 3 then apply("01"); end if;
        rst <= '1';
        apply(C_PATTERNS(p), 2);
        rst <= '0';
        apply(C_PATTERNS(p), 2);
        if C_PATTERNS(p) /= "00" then
          drive(("11", "01", "00"));
        end if;
        expect("UT-PAS-07", 0, 0, 0);
        drive(("10", "11", "01", "00"));   expect("UT-PAS-07", 1, 0, 0);
      end loop;
    end loop;
    -- Geçişin tamamlanacağı clock döngüsünün tam içinde reset
    drive(("10", "11", "01"));
    wait until rising_edge(clk);
    rst <= '1';
    apply("00");
    rst <= '0';
    apply("00", 3);                        expect("UT-PAS-07", 0, 0, 0);

    -- UT-PAS-08: bir clock aralıklı ardışık araçlar
    for i in 1 to 10 loop
      drive(("10", "11", "01", "00"));
    end loop;
    expect("UT-PAS-08", 10, 0, 0);
    for i in 1 to 5 loop
      drive(("10", "11", "01", "00"));
      drive(("01", "11", "10", "00"));
    end loop;
    expect("UT-PAS-08", 5, 5, 0);

    -- UT-PAS-12: belgelenmiş sınırlama. Arada boşluk olmayan iki araç, tereddüt eden tek bir
    -- araçla tamamen aynı görünür; bu yüzden belirtilen sonuç tek geçiştir.
    drive(("10", "11", "01", "11", "10", "11", "01", "00"));   expect("UT-PAS-12", 1, 0, 0);

    -- UT-PAS-11: sensör aralığından uzun tek bir aracın rastgele hareketi
    random_vehicle(spacing => 3, length => 5, moves => 20000);
    random_vehicle(spacing => 4, length => 9, moves => 20000);
    random_vehicle(spacing => 2, length => 3, moves => 20000);

    check(checks, not G_FORCE_FAIL, "FORCED", "intentional failure");
    report_pass("tb_passage_fsm", checks);
    stop;
    wait;
  end process p_main;
end architecture sim;
