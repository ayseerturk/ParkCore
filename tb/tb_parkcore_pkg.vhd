-- UT-PKG: genişlik fonksiyonları. Beklenen değerler elle yazılmıştır.

library std;
use std.env.all;

use work.parkcore_pkg.all;
use work.tb_support_pkg.all;

entity tb_parkcore_pkg is
  generic (
    G_FORCE_FAIL : boolean := false
  );
end entity tb_parkcore_pkg;

architecture sim of tb_parkcore_pkg is
begin
  p_main : process
    variable checks : natural := 0;
  begin
    check(checks, bits_for_value(0) = 1,   "UT-PKG-01", "0 needs 1 bit");
    check(checks, bits_for_value(1) = 1,   "UT-PKG-01", "1 needs 1 bit");
    check(checks, bits_for_value(2) = 2,   "UT-PKG-01", "2 needs 2 bits");
    check(checks, bits_for_value(3) = 2,   "UT-PKG-01", "3 needs 2 bits");
    check(checks, bits_for_value(4) = 3,   "UT-PKG-01", "4 needs 3 bits");
    check(checks, bits_for_value(255) = 8, "UT-PKG-01", "255 needs 8 bits");
    check(checks, bits_for_value(256) = 9, "UT-PKG-01", "256 needs 9 bits");

    check(checks, total_count_width(3, 10) = 6,    "UT-PKG-02", "3x10: 0 to 63");
    check(checks, floor_count_width(10) = 5,       "UT-PKG-02", "10: 0 to 31");
    check(checks, floor_index_width(3) = 2,        "UT-PKG-02", "3 floors");
    check(checks, total_count_width(1, 1) = 2,     "UT-PKG-02", "1x1: 0 to 3");
    check(checks, floor_index_width(1) = 1,        "UT-PKG-02", "1 floor still needs a bit");
    check(checks, floor_index_width(16) = 4,       "UT-PKG-02", "16 floors");
    check(checks, total_count_width(16, 255) = 13, "UT-PKG-02", "4080 needs 12 bits plus 1");

    -- Söz verilen pay: nominal kapasitenin en az iki katı sığar.
    for floors in 1 to 16 loop
      for capacity in 1 to 255 loop
        check(checks, 2 ** total_count_width(floors, capacity) - 1 >= 2 * floors * capacity,
              "UT-PKG-03", "total headroom");
      end loop;
    end loop;

    check(checks, not G_FORCE_FAIL, "FORCED", "intentional failure");
    report_pass("tb_parkcore_pkg", checks);
    stop;
    wait;
  end process p_main;
end architecture sim;
