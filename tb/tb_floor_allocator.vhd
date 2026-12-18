-- UT-STA-02: sonuçları elle yazılmış yönlendirilmiş durumlar, ardından çok sayıda sayı deseni.
-- UT-STA-03: her kat çifti, eşit ve bir araç farklı.
-- Desenler aramanın tekrarıyla değil, kuralın tanımıyla değerlendirilir (hiçbir kat daha
-- boş değildir, hiçbir alt kat eşit derecede boş değildir).

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library std;
use std.env.all;

use work.parkcore_pkg.all;
use work.tb_support_pkg.all;

entity tb_floor_allocator is
  generic (
    G_FLOORS     : integer  := 3;
    G_CAPACITY   : integer  := 10;
    G_SEED       : positive := 1;
    G_FORCE_FAIL : boolean  := false
  );
end entity tb_floor_allocator;

architecture sim of tb_floor_allocator is
  constant C_PERIOD  : time     := 10 ns;
  constant C_FLOOR_W : positive := floor_count_width(G_CAPACITY);

  type t_phase is (PH_START, PH_ALL_EMPTY, PH_TIE_2_3, PH_ONE_FREE, PH_OVERFULL, PH_ALL_FULL,
                   PH_PAIRS, PH_PATTERNS);
  signal phase : t_phase := PH_START;

  signal clk       : std_logic := '0';
  signal rst       : std_logic := '1';
  signal admit     : std_logic := '0';
  signal counts    : unsigned(G_FLOORS * C_FLOOR_W - 1 downto 0) := (others => '0');
  signal available : std_logic;
  signal assigned  : unsigned(floor_index_width(G_FLOORS) - 1 downto 0);
  signal valid     : std_logic;
begin
  clk <= not clk after C_PERIOD / 2;

  dut : entity work.floor_allocator
    generic map (G_FLOORS => G_FLOORS, G_FLOOR_CAPACITY => G_CAPACITY)
    port map (clk => clk, rst => rst, admit => admit, floor_counts => counts,
              entry_clear => '1', entry_passed => '0', floor_passed => (others => '0'),
              ramps_empty => '1', has_space => '0',
              floor_available => available, assigned_floor => assigned, assigned_valid => valid);

  p_main : process
    variable checks : natural := 0;
    variable seed1, seed2 : positive := G_SEED;
    type t_list is array (natural range <>) of natural;
    variable list   : t_list(0 to G_FLOORS - 1);
    variable r      : real;
    variable choice, before : natural;
    variable any_free : boolean;

    procedure apply(values : t_list) is
    begin
      for n in 0 to G_FLOORS - 1 loop
        counts((n + 1) * C_FLOOR_W - 1 downto n * C_FLOOR_W)
          <= to_unsigned(values(values'low + n), C_FLOOR_W);
      end loop;
      wait for C_PERIOD / 4;
    end procedure apply;

    procedure pulse_admit is
    begin
      admit <= '1';
      wait until rising_edge(clk);
      admit <= '0';
      wait for C_PERIOD / 4;
    end procedure pulse_admit;

    procedure start_phase(value : t_phase) is
    begin
      phase <= value;
      report "EVIDENCE " & t_phase'image(value) & " starts at " & time'image(now);
    end procedure start_phase;

    -- kat gereksinimlerdeki gibi yazılır: 1 = en alt kat
    procedure expect(values : t_list; floor : positive; message : string) is
    begin
      apply(values);
      check(checks, available = '1', "UT-STA-02", message & ": available");
      pulse_admit;
      check(checks, assigned = floor - 1 and valid = '1', "UT-STA-02", message);
    end procedure expect;
  begin
    for i in 1 to 2 loop
      wait until rising_edge(clk);
    end loop;
    wait for C_PERIOD / 4;
    check(checks, valid = '0' and assigned = 0, "UT-STA-02", "no assignment after reset");
    pulse_admit;
    check(checks, valid = '0', "UT-STA-02", "reset dominates admit");
    rst <= '0';

    if G_FLOORS = 3 and G_CAPACITY = 10 then
      start_phase(PH_ALL_EMPTY);
      expect((0, 0, 0), 1, "all empty");
      apply((5, 0, 0));
      wait until rising_edge(clk);
      wait for C_PERIOD / 4;
      check(checks, assigned = 0, "UT-STA-02", "stored choice does not follow the counts");
      start_phase(PH_TIE_2_3);
      expect((5, 2, 2), 2, "tie between floors 2 and 3");
      expect((4, 4, 4), 1, "tie between all");
      expect((3, 7, 3), 1, "tie between floors 1 and 3");
      expect((9, 8, 7), 3, "highest floor is emptiest");
      expect((9, 2, 7), 2, "middle floor is emptiest");
      start_phase(PH_ONE_FREE);
      expect((10, 10, 9), 3, "only floor 3 has a place");
      expect((10, 9, 10), 2, "only floor 2 has a place");
      start_phase(PH_OVERFULL);
      expect((12, 9, 31), 2, "overfull floors are skipped");
      expect((31, 10, 0), 3, "maximum count is skipped");
      start_phase(PH_ALL_FULL);
      apply((10, 10, 10));
      check(checks, available = '0', "UT-STA-02", "all full: no floor available");
      pulse_admit;
      check(checks, assigned = 2 and valid = '1', "UT-STA-02", "all full: nothing is stored");
      apply((11, 10, 31));
      check(checks, available = '0', "UT-STA-02", "full and overfull: no floor available");
    end if;

    -- UT-STA-03: iki kat en boş katlardır, diğerlerinin hepsi doludur. Taban, hâlâ bir yer
    -- bırakan en düşük ve en yüksek sayıdır.
    start_phase(PH_PAIRS);
    for base in 0 to 1 loop
      for low in 0 to G_FLOORS - 1 loop
        list      := (others => G_CAPACITY);
        list(low) := base * (G_CAPACITY - 1);
        apply(list);
        check(checks, available = '1', "UT-STA-03", "one free floor is enough");
        pulse_admit;
        check(checks, assigned = low, "UT-STA-03", "only free floor " & integer'image(low + 1));
        for high in low + 1 to G_FLOORS - 1 loop
          list       := (others => G_CAPACITY);
          list(low)  := base * (G_CAPACITY - 1);
          list(high) := base * (G_CAPACITY - 1);
          apply(list);
          pulse_admit;
          check(checks, assigned = low, "UT-STA-03", "tie between floors "
                & integer'image(low + 1) & " and " & integer'image(high + 1));
          list(low) := list(low) + 1;                -- şimdi üstteki kat daha boş
          apply(list);
          pulse_admit;
          check(checks, assigned = high, "UT-STA-03", "floor " & integer'image(high + 1)
                & " is emptier than floor " & integer'image(low + 1));
        end loop;
      end loop;
    end loop;

    start_phase(PH_PATTERNS);
    for i in 1 to 4000 loop
      for n in list'range loop
        uniform(seed1, seed2, r);
        if i mod 2 = 0 then                         -- dar aralık: çok sayıda eşitlik
          list(n) := maximum(0, G_CAPACITY - 1 + integer(floor(r * 3.0)));
        else                                        -- bütün aralık
          list(n) := integer(floor(r * real(2 ** C_FLOOR_W)));
        end if;
      end loop;
      apply(list);
      any_free := false;
      for n in list'range loop
        any_free := any_free or list(n) < G_CAPACITY;
      end loop;
      check(checks, (available = '1') = any_free, "UT-STA-02", "availability");
      before := to_integer(assigned);
      pulse_admit;
      choice := to_integer(assigned);
      if any_free then
        check(checks, choice < G_FLOORS, "UT-STA-02", "existing floor");
        check(checks, list(choice) < G_CAPACITY, "UT-STA-02", "chosen floor has a place");
        for n in list'range loop
          assert list(n) >= list(choice)
            report "CHECK_FAILED UT-STA-02: an emptier floor exists" severity error;
          assert n >= choice or list(n) /= list(choice)
            report "CHECK_FAILED UT-STA-02: tie must go to the lower floor" severity error;
        end loop;
      else
        check(checks, choice = before, "UT-STA-02", "nothing stored when all are full");
      end if;
    end loop;

    check(checks, not G_FORCE_FAIL, "FORCED", "intentional failure");
    report_pass("tb_floor_allocator", checks);
    stop;
    wait;
  end process p_main;
end architecture sim;
