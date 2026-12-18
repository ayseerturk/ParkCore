-- Kaydedilmiş girişleri parkcore_system'in RTL'i üzerinde yeniden oynatır ve bütün çıkışları,
-- yükselen kenardan hemen önce geçerli olacak şekilde, clock başına bir satır olarak yazar. Bu
-- satırlar timing simülasyonunun beklenen değerleridir (tb_system_replay.v). Her satırın çekirdek
-- kısmı fonksiyonel netlist testinin kaydıyla da karşılaştırılır: aynı değerler bir clock sonra. scripts/system_replay.py kullanır.
library ieee;  use ieee.std_logic_1164.all;  use ieee.numeric_std.all;
library std;   use std.textio.all;  use std.env.all;
use work.parkcore_pkg.all;

entity tb_system_record is
  generic (F : positive := 3; C : positive := 10; RES : boolean := false; EDGES : positive := 100);
end entity;

architecture sim of tb_system_record is
  constant TW : positive := total_count_width(F, C);
  constant FW : positive := floor_count_width(C);
  constant IW : positive := floor_index_width(F);
  signal clk : std_logic := '0';
  signal rst, emergency, ack : std_logic := '0';
  signal a, b : std_logic_vector(F + 1 downto 0) := (others => '0');
  signal eo, xo, den, av, full, cv, al, green, red, sf, dv, rv : std_logic;
  signal af, rf : unsigned(IW - 1 downto 0);
  signal tot, tr, dt, dr : unsigned(TW - 1 downto 0);
  signal fl, oc, fr : unsigned(F * FW - 1 downto 0);
  signal pc, dp : unsigned(6 downto 0);
  signal lv : std_logic_vector(1 downto 0);
  signal fg : std_logic_vector(5 downto 0);
  signal dl : std_logic_vector(3 downto 0);
  signal fp : unsigned(7 * F - 1 downto 0);
  signal la : std_logic_vector(4 * F - 1 downto 0);
  signal fu : std_logic_vector(F - 1 downto 0);
begin
  dut : entity work.parkcore_system generic map (F, C, 1000, 3, 30, 20, 400, RES)
    port map (clk, rst, a(0), b(0), a(1), b(1), a(F + 1 downto 2), b(F + 1 downto 2), emergency, ack,
              eo, xo, den, af, av, tot, fl, tr, pc, lv, full, cv, al, fg,
              green, red, sf, dv, dt, dr, dp, dl, oc, fr, fp, la, fu, rf, rv);

  p_inputs : process
    file stim : text open read_mode is "stim.txt";
    variable l : line;  variable t : integer;  variable v : std_logic_vector(2 * F + 6 downto 0);
  begin
    while not endfile(stim) loop
      readline(stim, l);  read(l, t);  read(l, v);
      if t * 1 ps > now then wait for t * 1 ps - now; end if;
      rst <= v(v'high);  emergency <= v(v'high - 1);  ack <= v(v'high - 2);
      a <= v(2 * F + 3 downto F + 2);  b <= v(F + 1 downto 0);
    end loop;
    wait;
  end process;

  p_clock : process
    constant CW : positive := 7 + IW + 2 * TW + F * FW + 15;
    file core : text open read_mode is "core.txt";  file result : text open write_mode is "expect.txt";
    variable l : line;  variable last, now_line : std_logic_vector(CW - 1 downto 0);  variable wrong : natural := 0;  variable r : std_logic := '1';
  begin
    wait for 4999 ps;
    for i in 0 to EDGES - 1 loop
      now_line := eo & xo & den & av & full & cv & al & std_logic_vector(af & tot & tr & fl & pc) & lv & fg;
      if i > 25 and r = '0' and now_line /= last then wrong := wrong + 1; end if;
      readline(core, l);  read(l, last);  r := rst;
      write(l, now_line & green & red & sf & dv & std_logic_vector(dt & dr & dp) & dl & std_logic_vector(oc & fr & fp) & la & fu & std_logic_vector(rf) & rv);
      writeline(result, l);
      wait for 1 ps;  clk <= '1';  wait for 5 ns;  clk <= '0';  wait for 4999 ps;
    end loop;
    report "RECORDED edges=" & integer'image(EDGES) & " core_outputs_not_one_clock_later=" & integer'image(wrong);
    finish;
  end process;
end architecture;
