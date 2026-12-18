"""Rezervasyon modunun, kapasite kuralının ve parkcore_system'in testlerinin başarısız olabildiğini denetler.

RTL'in bir kopyasına her seferinde bilerek bir hata koyar ve testleri GHDL ile çalıştırır
(GHDL'in yeri: scripts/toolpaths.py). Her hata bulunmalıdır. Takip edilen dosyalar değiştirilmez.

    python scripts/mutation_check.py        sonuç: build/mutation/result.txt
"""
import pathlib, shutil, subprocess, sys
import toolpaths

ROOT = pathlib.Path(__file__).resolve().parent.parent
GHDL = toolpaths.find_ghdl()
WORK = ROOT / "build/mutation"
SOURCES = ["parkcore_pkg", "tick_generator", "input_conditioner", "passage_fsm", "occupancy_manager",
           "occupancy_status", "floor_allocator", "entry_gate_fsm", "exit_gate_fsm", "fault_manager",
           "parkcore_top", "entry_sign", "floor_guidance", "parkcore_system"]
BENCHES = ["tb_support_pkg", "tb_floor_reservation", "tb_capacity", "tb_parkcore_top", "tb_floor_allocator", "tb_parkcore_system"]
RUNS = [("tb_floor_reservation", []), ("tb_floor_reservation", ["-gG_FLOORS=2", "-gG_CAPACITY=7"]),
        ("tb_floor_allocator", []),
        ("tb_capacity", []), ("tb_capacity", ["-gG_RESERVATION=true"]),
        ("tb_parkcore_top", ["-gG_RESERVATION=true", "-gG_RANDOM_STEPS=10000"])]
SYSTEM_RUNS = [("tb_parkcore_system", []), ("tb_parkcore_system", ["-gG_FLOORS=5", "-gG_CAPACITY=16", "-gG_STEPS=1000"])]
ALLOC, TOP, ENTRY = "floor_allocator", "parkcore_top", "entry_gate_fsm"
SIGN, GUIDE, SYSTEM = "entry_sign", "floor_guidance", "parkcore_system"
MUTANTS = [   # ad, dosya, eski metin, yeni metin
    ("reservation without an assignment", ALLOC, "create <= entry_passed and entering_assigned;", "create <= entry_passed;"),
    ("assignment flag survives turning back", ALLOC, "elsif entry_clear = '1' then", "elsif entry_passed = '1' then"),
    ("no release on arrival", ALLOC, "value := value - 1;", "null;"),
    ("no limit at 0", ALLOC, "if floor_passed(n) = '1' and value > 0 then", "if floor_passed(n) = '1' and create = '0' and value > 0 then"),
    ("full floors are not excluded", ALLOC, "full := '1';", "full := '0';"),
    ("ramps empty does not clear", ALLOC, "(ramps_empty_s or (overbooked and has_space_s))", "(overbooked and has_space_s)"),
    ("overbooking does not clear", ALLOC, "(ramps_empty_s or (overbooked and has_space_s))", "ramps_empty_s"),
    ("overbooking clears a full garage", ALLOC, "(overbooked and has_space_s)", "overbooked"),
    ("new reservation is cleared at once", ALLOC, " and not create_old;", ";"),
    ("choice stored with old keys", ALLOC, "elsif store_choice = '1' then", "elsif admit = '1' and available = '1' then"),
    ("upper limit wraps", ALLOC, "assigned_floor = n and value < C_RESERVED_MAX then\n              value := value + 1;",
     "assigned_floor = n then\n              value := (value + 1) mod (C_RESERVED_MAX + 1);"),
    ("reset keeps the reservations", ALLOC, # reset'ten sonraki ramps_empty_s değeri de onları siler; bu yüzden ikisi de kaldırılmalı
     "          reserved          <= (others => 0);\n          entering_assigned <= '0';\n          store_choice      <= '0';\n"
     "          create_old        <= '0';\n          keys              <= (others => '0');\n          ramps_empty_s     <= '1';\n",
     "          entering_assigned <= '0';\n          store_choice      <= '0';\n"
     "          create_old        <= '0';\n          keys              <= (others => '0');\n          ramps_empty_s     <= '0';\n"),
    ("tie goes to the higher floor", ALLOC, "key_of(search_keys, high) < key_of(search_keys, low)", "key_of(search_keys, high) <= key_of(search_keys, low)"),
    ("reservations ignored", ALLOC, "to_unsigned(reserved(n), C_FLOOR_W))", "to_unsigned(0, C_FLOOR_W))"),   # anahtar = sayı + 0
    ("arrivals connected to departures", TOP, "floor_passed => pass_ab(", "floor_passed => pass_ba("),
    ("mode generic not connected", TOP, "G_RESERVATION_EN => G_RESERVATION_EN)", "G_RESERVATION_EN => false)"),
    ("full garage admits", TOP, "floor_available and not full;", "floor_available;"),
    ("emergency does not open a refusal", ENTRY, "when ST_DENIED =>\n        if emergency = '1' then", "when ST_DENIED =>\n        if false then"),
    ("arm closes on a refused vehicle", ENTRY, "if zone_clear = '1' then\n          state_next      <= ST_HOLD_OPEN;", "if zone_clear = '1' or (unassigned = '1' and has_space = '0') then\n          state_next      <= ST_HOLD_OPEN;"),
    # Listede yok, çünkü bu çekirdekle hiçbir test onları bulamaz: ışıktaki "not denied" (geçerli sayılarla
    # açık kolda bir ret dolu bir garaj gerektirir, bu da ışığı zaten kırmızı yapar) ve yeşilden önceki bekleme
    # süresi (bir clock farkla oturan iki synchronizer'ı örter; bir simülasyon bunu üretmez).
    ("green for a close follower", SIGN, "and not await_free_zone and", "and"),
    ("green in a full garage", SIGN, "and not garage_full ", ""),
    ("green in an emergency", SIGN, "and not garage_full and not emergency", "and not garage_full"),
    ("green with invalid counts", SIGN, "and not count_fault ", ""),
    ("green after a sensor fault", SIGN, "and not entry_fault and not seq_fault and not timeout", "and not seq_fault and not timeout"),
    ("time limit ignored", SIGN, "if seq_fault = '1' or timeout = '1' then", "if seq_fault = '1' then"),
    ("refused vehicle causes a time limit", SIGN, "supervise_en <= barrier_open or not denied;", "supervise_en <= '1';"),
    ("fault cleared while still present", SIGN, "if seq_fault = '1' or timeout = '1' then\n          entry_fault <= '1';\n        elsif alarm_ack = '1' then\n          entry_fault <= '0';",
     "if alarm_ack = '1' then\n          entry_fault <= '0';\n        elsif seq_fault = '1' or timeout = '1' then\n          entry_fault <= '1';"),
    ("display of invalid counts", GUIDE, "started and not count_fault", "started"),
    ("count and percentage of different clocks", GUIDE, "total_2 <= total_1", "total_2 <= total_count"),
    ("80 % is yellow", GUIDE, "percent >= 80", "percent > 80"),
    ("50 % is green", GUIDE, "percent >= 50", "percent >= 51"),
    ("recommendation for a refused vehicle", GUIDE, "and not entry_denied ", ""),
    ("recommendation in an emergency", GUIDE, "and not emergency ", ""),
    ("one floor is missing in the sum", GUIDE, "3 * g + 2,", "3 * g + 1,"),
    ("full floor not reported", GUIDE, "count_2 >= G_FLOOR_CAPACITY", "count_2 > G_FLOOR_CAPACITY"),
    ("arms start closed", SYSTEM, "reg_entry_barrier_open  : std_logic := '1'", "reg_entry_barrier_open  : std_logic := '0'"),
    ("reset closes the exit", SYSTEM, "reg_exit_barrier_open   <= '1'", "reg_exit_barrier_open   <= '0'"),
    ("barrier command not registered with the rest", SYSTEM, "  entry_barrier_open <= reg_entry_barrier_open;", "  entry_barrier_open <= core_entry_barrier_open;"),
    ("arms exchanged", SYSTEM, "<= core_exit_barrier_open;", "<= core_entry_barrier_open;"),
]


def ghdl(*arguments):
    run = subprocess.run([str(GHDL), *arguments], cwd=WORK, capture_output=True, text=True, timeout=300)
    return run.returncode, run.stdout + run.stderr


def test(name, change=None):
    for old in WORK.glob("*.cf"):
        old.unlink()
    for unit in SOURCES:
        text = (ROOT / f"src/{unit}.vhd").read_text(encoding="utf-8").replace("\r\n", "\n")
        if change and change[0] == unit:
            if text.count(change[1]) != 1:
                return f"INVALID mutant: text found {text.count(change[1])} times"
            text = text.replace(change[1], change[2])
        (WORK / f"{unit}.vhd").write_text(text, encoding="utf-8", newline="\n")
        code, log = ghdl("-a", "--std=08", f"{unit}.vhd")
        if code:
            return "INVALID mutant: does not compile\n" + log
    for unit in BENCHES:
        code, log = ghdl("-a", "--std=08", str(ROOT / f"tb/{unit}.vhd"))
        assert code == 0, log
    runs = SYSTEM_RUNS if change and change[0] in (SIGN, GUIDE, SYSTEM) else RUNS if change else RUNS + SYSTEM_RUNS
    for top, generics in runs:
        code, log = ghdl("-e", "--std=08", top)
        assert code == 0, log
        code, log = ghdl("-r", "--std=08", top, *generics, "--assert-level=error", "--stop-time=1000sec")
        if code or log.count(f"TEST_PASSED: {top}") != 1:
            reason = next((line.split("CHECK_FAILED ")[1] for line in log.splitlines() if "CHECK_FAILED" in line),
                          "no completion marker")
            return f"FOUND by {top} {' '.join(generics)}: {reason}"
    return "NOT FOUND"


shutil.rmtree(WORK, ignore_errors=True)
WORK.mkdir(parents=True)
lines = [f"unchanged design: {test('unchanged')}"]
print(lines[0], flush=True)
found = 0
for name, unit, old, new in MUTANTS:
    result = test(name, (unit, old, new))
    found += result.startswith("FOUND")
    lines.append(f"{name}: {result}")
    print(lines[-1], flush=True)
ok = found == len(MUTANTS) and lines[0].endswith("NOT FOUND")
lines.append(f"{found}/{len(MUTANTS)} errors found, {'PASSED' if ok else 'FAILED'}")
print(lines[-1])
(WORK / "result.txt").write_text("\n".join(lines) + "\n", encoding="utf-8")
sys.exit(not ok)
