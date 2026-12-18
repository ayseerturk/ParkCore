"""F-03 performans deneyi: floor_allocator'ın iki modunda, aynı seed'lerle tb_traffic.

    python scripts/traffic_experiment.py [<çıktı dosyası>]

Ham satırlar ve tablo build/traffic_result.txt dosyasına (ya da verilen dosyaya) gider.
missed: yerleri dolu ya da söz verilmiş bir kata gönderilen kabul edilmiş sürücüler, %
above:  zaten dolu olan bir kata varışlar, kabul edilen araçların %'si olarak
Trafik yapaydır ve yoğundur. Sayılar iki modu karşılaştırır; gerçek bir garajı
öngörmez.
"""
import concurrent.futures as futures, pathlib, re, shutil, subprocess, sys
import toolpaths

ROOT = pathlib.Path(__file__).resolve().parent.parent
GHDL = toolpaths.find_ghdl()
WORK = ROOT / "build/traffic"
OUT = pathlib.Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else ROOT / "build/traffic_result.txt"
FILES = ["src/" + n for n in ("parkcore_pkg tick_generator input_conditioner passage_fsm occupancy_manager "
         "occupancy_status floor_allocator entry_gate_fsm exit_gate_fsm fault_manager parkcore_top").split()]
FILES += ["tb/tb_support_pkg", "tb/tb_traffic"]
CASES = [(100, 0), (90, 0), (70, 0), (0, 0), (100, 10), (90, 10)]      # ışığa uyma %, katsız ayrılma %
SEEDS, STEPS = range(1, 11), 40000


def ghdl(*arguments):
    run = subprocess.run([str(GHDL), *arguments], cwd=WORK, capture_output=True, text=True)
    assert run.returncode == 0, run.stdout + run.stderr
    return run.stdout + run.stderr


def one(job):
    (follow, no_visit), mode, seed = job
    log = ghdl("-r", "--std=08", "tb_traffic", f"-gG_FOLLOW_PERCENT={follow}", f"-gG_NO_VISIT_PERCENT={no_visit}",
               f"-gG_RESERVATION={mode}", f"-gG_SEED={seed}", f"-gG_STEPS={STEPS}", "--assert-level=error")
    assert log.count("TEST_PASSED: tb_traffic") == 1
    return job, re.search(r"TRAFFIC .*", log).group()


shutil.rmtree(WORK, ignore_errors=True)
WORK.mkdir(parents=True)
for name in FILES:
    ghdl("-a", "--std=08", str(ROOT / f"{name}.vhd"))
ghdl("-e", "--std=08", "tb_traffic")
jobs = [(case, mode, seed) for case in CASES for mode in ("false", "true") for seed in SEEDS]
with futures.ThreadPoolExecutor(4) as pool:
    results = dict(pool.map(one, jobs))

table = ["follow% no_visit% | default: admitted missed% above% (per seed min-max missed%) | reservations: the same"]
for case in CASES:
    line = f"{case[0]:7} {case[1]:9} "
    for mode in ("false", "true"):
        rows = [{k: int(v) for k, v in re.findall(r"(admitted|missed|above)=(\d+)", results[case, mode, s])} for s in SEEDS]
        total = {k: sum(r[k] for r in rows) for k in rows[0]}
        share = [100 * r["missed"] / r["admitted"] for r in rows]
        line += (f"| {total['admitted']:6} {100 * total['missed'] / total['admitted']:6.2f} "
                 f"{100 * total['above'] / total['admitted']:6.2f} ({min(share):.1f}-{max(share):.1f}) ")
    table.append(line)
OUT.parent.mkdir(parents=True, exist_ok=True)
OUT.write_text("\n".join(table + [""] + [results[j] for j in jobs]) + "\n", encoding="utf-8")
print("\n".join(table))
