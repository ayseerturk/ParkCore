-- Regresyon betiğinin her tür hatayı tanıdığını kanıtlar.
-- Tasarımı değil, betiği test eder.

library std;
use std.env.all;

use work.tb_support_pkg.all;

entity tb_harness_selftest is
  generic (
    G_MODE : natural := 0
  );
end entity tb_harness_selftest;

architecture sim of tb_harness_selftest is
  signal clk : bit := '0';
begin
  clk <= not clk after 5 ns;

  p_main : process
    variable checks  : natural := 0;
    variable bounded : natural range 0 to 3 := 3;
  begin
    wait for 20 ns;
    check(checks, true, "SELF", "always true");
    case G_MODE is
      when 1      => check(checks, false, "SELF", "intentional check failure");
      when 2      => report "intentional severity failure" severity failure;
      when 3      => stop;                       -- düzgün biter ama işaret olmadan
      when 4      => wait;                       -- simülasyon zamanı ilerlerken takılır
      when 5      => loop null; end loop;        -- simülasyon zamanı ilerlemeden takılır
      when 6      => bounded := bounded + 1;     -- çalışma anında aralık ihlali
      when 7      => report_pass("tb_harness_selftest", checks);   -- işaret iki kez yazdırılır
      when others => null;
    end case;
    report_pass("tb_harness_selftest", checks);
    stop;
    wait;
  end process p_main;
end architecture sim;
