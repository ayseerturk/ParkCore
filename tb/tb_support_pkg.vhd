-- Bütün testbench'lerin ortak kullandığı küçük yardımcılar.

package tb_support_pkg is

  -- Denetimi sayar; yanlış bir koşul severity error ile bildirilir. Regresyon
  -- --assert-level=error kullandığı için bu koşuyu sonlandırır.
  procedure check(variable checks : inout natural; condition : in boolean;
                  id : in string; message : in string);

  -- Tamamlanma işareti. Başarılı bir testin son işlemi olmalıdır.
  procedure report_pass(name : in string; checks : in natural);

end package tb_support_pkg;

package body tb_support_pkg is

  procedure check(variable checks : inout natural; condition : in boolean;
                  id : in string; message : in string) is
  begin
    checks := checks + 1;
    assert condition report "CHECK_FAILED " & id & ": " & message severity error;
  end procedure check;

  procedure report_pass(name : in string; checks : in natural) is
  begin
    assert checks > 0 report name & ": no checks were executed" severity error;
    report "CHECKS_EXECUTED: " & integer'image(checks) severity note;
    report "TEST_PASSED: " & name severity note;
  end procedure report_pass;

end package body tb_support_pkg;
