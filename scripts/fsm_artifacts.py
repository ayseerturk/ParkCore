"""ParkCore'un FSM çıktıları: diyagramlar, tablolar ve denetimler için tek bir spesifikasyon.

  python scripts/fsm_artifacts.py            denetler, sonra build/fsm/ altına yazar
  python scripts/fsm_artifacts.py --out D    denetler, sonra D klasörüne yazar
  python scripts/fsm_artifacts.py --check    yalnızca denetler

Denetimler
  1. Kaynak: src/*.vhd içindeki durumlar, başlangıç durumu ve geçişler spesifikasyona eşittir.
  2. Davranış: regresyonun dalga biçimleri yeniden oynatılır. Her yükselen clock kenarında
     RTL'in gerçek durumu, zamanlayıcısı ve çıkışları spesifikasyonun öngördüğü gibi olmalı
     ve her geçiş en az bir kez kullanılmış olmalıdır.
  3. Vivado: FSM çıkarımının bulduğu durumlar aynıdır (bir sentez log'u varsa).

Diyagramları bu betik spesifikasyondan çizer. Bir aracın ekran görüntüleri değildir:
Vivado 2022.2 durumları ve kodlamayı çıkarır, ama durum diyagramı çizmez.
matplotlib'li Python 3 ve scripts/run_regression.ps1 sonuçları gerekir.
"""
import collections, pathlib, re, subprocess, sys
import toolpaths

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = ROOT / "build/fsm"
GHWDUMP = toolpaths.find_ghwdump()
REG = ROOT / "build/regression"

# ------------------------------------------------------------------ spesifikasyon
# Satır: id, başlangıç, hedef, koşul (metin), koşul (Python), eylem (metin), etkiler.
# Bir durumun satırları yukarıdan aşağı denenir; doğru olan ilk satır uygulanır.
# Doğru satır yoksa durum aynı kalır. Reset bütün satırlardan önceliklidir.
# v: a, b, emg, space, tick, timer, un (unassigned) ve HOLD, TRAVEL sınırları.
REQ = "A=1, B=0"
OCC = "A=1 or B=1"
def occupied(v): return v.a or v.b
def request(v): return v.a and not v.b

ENTRY = dict(
    name="entry_gate_fsm", title="Entry FSM (Giriş FSM)", start="ST_HOLD_OPEN",
    states=["ST_CLOSED", "ST_DENIED", "ST_OPEN", "ST_HOLD_OPEN", "ST_CLOSING"],
    rows=[
        ("E1", "ST_CLOSED", "ST_HOLD_OPEN", "emergency", lambda v: v.emg, "", {}),
        ("E2", "ST_CLOSED", "ST_OPEN", f"{REQ}, has_space", lambda v: request(v) and v.space, "admit", {"admit": 1}),
        ("E3", "ST_CLOSED", "ST_DENIED", f"{REQ}, no space", lambda v: request(v), "", {}),
        ("E4", "ST_DENIED", "ST_HOLD_OPEN", "emergency", lambda v: v.emg, "", {}),
        ("E5", "ST_DENIED", "ST_CLOSED", "A=0", lambda v: not v.a, "", {}),
        ("E6", "ST_DENIED", "ST_OPEN", f"{REQ}, has_space", lambda v: request(v) and v.space, "admit", {"admit": 1}),
        ("E7", "ST_OPEN", "ST_HOLD_OPEN", "A=0, B=0", lambda v: not occupied(v), "unassigned := 0", {"un": 0}),
        ("E8", "ST_OPEN", "ST_OPEN", f"unassigned, {REQ}, has_space", lambda v: v.un and request(v) and v.space,
         "admit, unassigned := 0", {"admit": 1, "un": 0}),
        ("E9", "ST_HOLD_OPEN", "ST_OPEN", OCC, occupied,
         "admit if A=1, B=0 with space; unassigned := 1 if A=1, B=0 without space", "arrival"),
        ("E10", "ST_HOLD_OPEN", "ST_CLOSING", "clear for G_HOLD_OPEN_MS, no emergency",
         lambda v: not v.emg and v.tick and v.timer == v.HOLD - 1, "", {}),
        ("E11", "ST_CLOSING", "ST_OPEN", OCC, occupied, "same as E9", "arrival"),
        ("E12", "ST_CLOSING", "ST_HOLD_OPEN", "emergency", lambda v: v.emg, "", {}),
        ("E13", "ST_CLOSING", "ST_CLOSED", "G_CLOSE_TRAVEL_MS elapsed", lambda v: v.tick and v.timer == v.TRAVEL - 1, "", {}),
    ],
    outputs=["entry_barrier_open", "entry_denied", "supervise_en", "admit"],
    table=[
        ("ST_CLOSED", "0", "0", "1", "1 on E2"),
        ("ST_DENIED", "0", "1", "0", "1 on E6"),
        ("ST_OPEN", "1", "1 if unassigned, A=1, B=0, no space, no emergency; else 0", "1", "1 on E8"),
        ("ST_HOLD_OPEN", "1", "0", "1", "1 on E9 if A=1, B=0 with space"),
        ("ST_CLOSING", "0", "0", "1", "1 on E11 if A=1, B=0 with space"),
    ])

EXIT = dict(
    name="exit_gate_fsm", title="Exit FSM (Çıkış FSM)", start="ST_HOLD_OPEN",
    states=["ST_CLOSED", "ST_OPEN", "ST_HOLD_OPEN", "ST_CLOSING"],
    rows=[
        ("X1", "ST_CLOSED", "ST_HOLD_OPEN", "emergency", lambda v: v.emg, "", {}),
        ("X2", "ST_CLOSED", "ST_OPEN", REQ, request, "", {}),
        ("X3", "ST_OPEN", "ST_HOLD_OPEN", "A=0, B=0", lambda v: not occupied(v), "", {}),
        ("X4", "ST_HOLD_OPEN", "ST_OPEN", OCC, occupied, "", {}),
        ("X5", "ST_HOLD_OPEN", "ST_CLOSING", "clear for G_HOLD_OPEN_MS, no emergency",
         lambda v: not v.emg and v.tick and v.timer == v.HOLD - 1, "", {}),
        ("X6", "ST_CLOSING", "ST_OPEN", OCC, occupied, "", {}),
        ("X7", "ST_CLOSING", "ST_HOLD_OPEN", "emergency", lambda v: v.emg, "", {}),
        ("X8", "ST_CLOSING", "ST_CLOSED", "G_CLOSE_TRAVEL_MS elapsed", lambda v: v.tick and v.timer == v.TRAVEL - 1, "", {}),
    ],
    outputs=["exit_barrier_open"],
    table=[("ST_CLOSED", "0"), ("ST_OPEN", "1"), ("ST_HOLD_OPEN", "1"), ("ST_CLOSING", "0")])

def passage_rows():
    ab = [("ST_RESYNC", "00", "ST_CLEAR", ""), ("ST_CLEAR", "10", "ST_AB_START", ""), ("ST_CLEAR", "01", "ST_BA_START", ""),
          ("ST_AB_START", "11", "ST_AB_MIDDLE", ""), ("ST_AB_START", "00", "ST_CLEAR", "aborted, no event"),
          ("ST_AB_MIDDLE", "01", "ST_AB_END", ""), ("ST_AB_MIDDLE", "10", "ST_AB_START", "reversing"),
          ("ST_AB_END", "00", "ST_CLEAR", "pass_ab"), ("ST_AB_END", "11", "ST_AB_MIDDLE", "reversing"),
          ("ST_BA_START", "11", "ST_BA_MIDDLE", ""), ("ST_BA_START", "00", "ST_CLEAR", "aborted, no event"),
          ("ST_BA_MIDDLE", "10", "ST_BA_END", ""), ("ST_BA_MIDDLE", "01", "ST_BA_START", "reversing"),
          ("ST_BA_END", "00", "ST_CLEAR", "pass_ba"), ("ST_BA_END", "11", "ST_BA_MIDDLE", "reversing")]
    bad = [("ST_CLEAR", "11"), ("ST_AB_START", "01"), ("ST_AB_MIDDLE", "00"), ("ST_AB_END", "10"),
           ("ST_BA_START", "10"), ("ST_BA_MIDDLE", "00"), ("ST_BA_END", "01")]
    def make(k, s, p, t, act):
        effect = {act: 1} if act in ("pass_ab", "pass_ba", "seq_fault") else {}
        return (k, s, t, f"AB = {p}", lambda v, p=p: f"{v.a}{v.b}" == p, act, effect)
    return ([make(f"P{i}", s, p, t, act) for i, (s, p, t, act) in enumerate(ab, 1)]
            + [make(f"F{i}", s, p, "ST_RESYNC", "seq_fault") for i, (s, p) in enumerate(bad, 1)])

PASSAGE = dict(
    name="passage_fsm", title="Floor Passage FSM (Kat Geçiş FSM)", start="ST_RESYNC",
    states=["ST_RESYNC", "ST_CLEAR", "ST_AB_START", "ST_AB_MIDDLE", "ST_AB_END", "ST_BA_START", "ST_BA_MIDDLE", "ST_BA_END"],
    rows=passage_rows(),
    outputs=["pass_ab", "pass_ba", "seq_fault", "timeout"],
    table=[
        ("ST_RESYNC", "0", "0", "0", "1 after G_TIMEOUT_MS here"), ("ST_CLEAR", "0", "0", "1 on F1", "0"),
        ("ST_AB_START", "0", "0", "1 on F2", "1 after G_TIMEOUT_MS here"), ("ST_AB_MIDDLE", "0", "0", "1 on F3", "1 after G_TIMEOUT_MS here"),
        ("ST_AB_END", "1 on P8", "0", "1 on F4", "1 after G_TIMEOUT_MS here"), ("ST_BA_START", "0", "0", "1 on F5", "1 after G_TIMEOUT_MS here"),
        ("ST_BA_MIDDLE", "0", "0", "1 on F6", "1 after G_TIMEOUT_MS here"), ("ST_BA_END", "0", "1 on P14", "1 on F7", "1 after G_TIMEOUT_MS here"),
    ])
FSMS = [ENTRY, EXIT, PASSAGE]

def fire(fsm, state, v):
    """Bu durumda kullanılan geçiş ya da None."""
    for row in fsm["rows"]:
        if row[1] == state and row[4](v):
            return row
    return None

def effects(row, v):
    if row is None: return {}
    if row[6] == "arrival":
        return {"admit": int(request(v) and v.space), "un": int(request(v) and not v.space)}
    return row[6]

# ------------------------------------------------------------------ denetim 1: kaynak
def check_source(fsm):
    text = re.sub(r"--.*", "", (ROOT / f"src/{fsm['name']}.vhd").read_text(encoding="utf-8"))
    states = re.findall(r"ST_\w+", re.search(r"type t_\w+_state is \((.*?)\);", text, re.S).group(1))
    start = re.search(r"signal state\s*:\s*\w+\s*:=\s*(ST_\w+)", text).group(1)
    reset = re.search(r"if rst = '1' then\s*state\s*<=\s*(ST_\w+)", text).group(1)
    body = re.search(r"case state is(.*?)end process p_next", text, re.S).group(1)
    found = set()
    parts = re.split(r"when (ST_\w+) =>", body)
    for name, part in zip(parts[1::2], parts[2::2]):
        part = part.split("end case;\n\n    if invalid")[0]
        found |= {(name, t) for t in re.findall(r"state_next\s*<=\s*(ST_\w+)", part)}
        if "invalid := '1'" in part: found.add((name, "ST_RESYNC"))
    wanted = {(r[1], r[2]) for r in fsm["rows"] if r[1] != r[2]}
    assert sorted(states) == sorted(fsm["states"]), (fsm["name"], "states differ")
    assert start == reset == fsm["start"], (fsm["name"], "start state differs")
    assert found == wanted, (fsm["name"], "transitions differ", found ^ wanted)
    return f"{len(states)} states, {len(wanted)} state changes, start {start}"

# ------------------------------------------------------------------ denetim 2: davranış
class Values: pass

def replay(fsm, wave, instance, limits, seen):
    """Bir RTL örneğini her clock kenarında spesifikasyonla karşılaştırır."""
    listing = subprocess.run([GHWDUMP, "-H", wave], capture_output=True, text=True, check=True).stdout
    number = {}
    for m in re.finditer(r"^(?:signal|port-\w+) (\S+): .*?: #(\d+)\s*$", listing, re.M):
        path, name = m.group(1).rsplit("/", 1)
        if path.lower() == instance: number[name] = m.group(2)
    names = {n: k for k, n in number.items()}
    need = ["clk", "rst", "tick", "sensor_a", "sensor_b", "state"] + fsm["outputs"]
    need += ["idle_ticks", "supervise_en"] if fsm is PASSAGE else ["timer_ticks", "emergency"]
    need += ["has_space", "unassigned"] if fsm is ENTRY else []
    missing = [n for n in need if n not in number]
    assert not missing, (instance, "signals not found", missing)
    wanted = ",".join(str(i) for i in sorted({int(number[n]) for n in need}))
    dump = subprocess.Popen([GHWDUMP, "-s", "-f", wanted, wave], stdout=subprocess.PIPE, text=True)
    alias = collections.defaultdict(list)
    for n in need: alias[number[n]].append(n)
    now, before, edges, skipped = {}, {}, 0, 0
    inputs = [n for n in need if n in ("rst", "tick", "sensor_a", "sensor_b", "emergency", "has_space", "supervise_en")]
    time = None

    def settle():            # bir zamanın bütün delta döngüleri bitti
        nonlocal before, edges, skipped
        if before and before["clk"] == "0" and now["clk"] == "1":
            # Birim testleri 'X' de enjekte eder; tablolar yalnızca 0 ve 1'i tanımlar
            if any(before[n] not in ("0", "1") for n in inputs): skipped += 1
            else:
                edges += 1
                compare(before, now)
        before = dict(now)

    def compare(old, new):
        v = Values()
        bit = lambda n: 1 if old[n] == "1" else 0
        v.a, v.b, v.tick = bit("sensor_a"), bit("sensor_b"), bit("tick")
        v.emg = bit("emergency") if "emergency" in old else 0
        v.space = bit("has_space") if "has_space" in old else 0
        v.un = bit("unassigned") if "unassigned" in old else 0
        timer = "idle_ticks" if fsm is PASSAGE else "timer_ticks"
        v.timer = int(old[timer])
        v.HOLD, v.TRAVEL, LIMIT = limits
        state, where = old["state"].upper(), (fsm["name"], wave.name, time)
        row = fire(fsm, state, v)
        eff = effects(row, v)
        reset = bit("rst")
        # kenardan önceki çıkışlar
        if fsm is PASSAGE:
            expected = {o: int(eff.get(o, 0) and not reset) for o in ("pass_ab", "pass_ba", "seq_fault")}
            expected["timeout"] = int(v.timer == LIMIT)
        else:
            expected = {fsm["outputs"][0]: int(state in ("ST_OPEN", "ST_HOLD_OPEN"))}
            if fsm is ENTRY:
                expected["entry_denied"] = int(state == "ST_DENIED" or (state == "ST_OPEN" and v.un and request(v)
                                                                       and not v.space and not v.emg))
                expected["supervise_en"] = int(state != "ST_DENIED")
                expected["admit"] = int(eff.get("admit", 0) and not reset)
        for o, value in expected.items():
            assert old[o] == str(value), (*where, state, o, "is", old[o], "expected", value)
        # kenardan sonraki durum ve zamanlayıcı
        target = row[2] if row else state
        if reset: target = fsm["start"]
        elif row: seen[row[0]] += 1
        else: seen["stay " + state] += 1
        assert new["state"].upper() == target, (*where, state, "went to", new["state"], "expected", target)
        if fsm is ENTRY:
            assert new["unassigned"] == str(0 if reset else eff.get("un", v.un)), (*where, "unassigned")
        if fsm is PASSAGE:
            run = not (reset or old["supervise_en"] != "1" or state == "ST_CLEAR" or target != state)
            expected_timer = min(v.timer + v.tick, LIMIT) if run else 0
        else:
            run = not (reset or target != state or v.emg)
            expected_timer = v.timer + (v.tick if state in ("ST_HOLD_OPEN", "ST_CLOSING") else 0) if run else 0
        assert int(new[timer]) == expected_timer, (*where, "timer", new[timer], expected_timer)

    for line in dump.stdout:
        if line.startswith("Time is"):
            t = line.split()[2]
            if time is not None and t != time: settle()
            time = t
        elif line.startswith("#"):
            key, value = line[1:].split(": ", 1)
            value = value.split(" (")[0].strip().strip("'")
            for n in alias.get(key, ()): now[n] = value
    settle()
    dump.wait()
    return edges, skipped

def check_behaviour():
    total = {}
    jobs = [(ENTRY, "entry_gate_seed1", "/tb_entry_gate_fsm/dut", (5, 4, 0)),
            (ENTRY, "entry_gate_seed2", "/tb_entry_gate_fsm/dut", (5, 4, 0)),
            (ENTRY, "entry_gate_slow_tick", "/tb_entry_gate_fsm/dut", (3, 6, 0)),
            (ENTRY, "system_3x10", "/tb_parkcore_top/dut/entry_gate", (30, 20, 0)),
            (EXIT, "exit_gate_seed1", "/tb_exit_gate_fsm/dut", (5, 4, 0)),
            (EXIT, "exit_gate_seed2", "/tb_exit_gate_fsm/dut", (5, 4, 0)),
            (EXIT, "exit_gate_slow_tick", "/tb_exit_gate_fsm/dut", (3, 6, 0)),
            (EXIT, "system_3x10", "/tb_parkcore_top/dut/exit_gate", (30, 20, 0)),
            (PASSAGE, "passage_seed1", "/tb_passage_fsm/dut", (0, 0, None)),
            (PASSAGE, "passage_seed2", "/tb_passage_fsm/dut", (0, 0, None)),
            (PASSAGE, "passage_seed3", "/tb_passage_fsm/dut", (0, 0, None))]
    jobs += [(PASSAGE, "system_3x10", f"/tb_parkcore_top/dut/g_zone({z})/passage", (0, 0, 400)) for z in range(5)]
    for fsm, run, instance, limits in jobs:
        wave = REG / f"{run}.ghw"
        if limits[2] is None:                      # birim testinin zaman aşımı, zamanlayıcı aralığından
            text = subprocess.run([GHWDUMP, "-H", wave], capture_output=True, text=True).stdout
            limits = (0, 0, int(re.search(r"dut/idle_ticks: integer range 0 to (\d+)", text).group(1)))
        seen, edges = total.setdefault(fsm["name"], (collections.Counter(), [0, 0]))
        count = replay(fsm, wave, instance.lower(), limits, seen)
        edges[0] += count[0]
        edges[1] += count[1]
    result = {}
    for fsm in FSMS:
        seen, edges = total[fsm["name"]]
        never = [r[0] for r in fsm["rows"] if not seen[r[0]]]
        assert not never, (fsm["name"], "transitions never taken", never)
        result[fsm["name"]] = (edges, {r[0]: seen[r[0]] for r in fsm["rows"]})
    return result

# ------------------------------------------------------------------ denetim 3: Vivado
def check_vivado():
    log = ROOT / "vivado/parkcore.runs/synth_1/runme.log"
    if not log.exists(): return None
    text = log.read_text(errors="replace")
    result = {}
    for block in re.finditer(r"State \|\s+New Encoding \|.*?\n-+\n(.*?)\n-+\n.*?using encoding '([\w-]+)' in module '(\w+)'", text, re.S):
        rows = re.findall(r"^\s*(st_\w+) \|\s*([01]+) \|", block.group(1), re.M)
        result[block.group(3)] = (block.group(2), [(a.upper(), b) for a, b in rows])
    for fsm in FSMS:
        assert fsm["name"] in result, (fsm["name"], "not extracted by Vivado")
        assert sorted(s for s, _ in result[fsm["name"]][1]) == sorted(fsm["states"]), (fsm["name"], "Vivado states differ")
    return result

# ------------------------------------------------------------------ çizim
LABELS = {   # oklardaki kısa metinler; koşulların tamamı tablodadır
    "E1": "E1 emergency", "E2": "E2 10, space / admit", "E3": "E3 10, no space", "E4": "E4 emergency", "E5": "E5 A = 0",
    "E6": "E6 10, space / admit", "E7": "E7 00", "E8": "E8 10, unassigned,\nspace / admit", "E9": "E9 not 00\n/ admit if 10, space",
    "E10": "E10 hold time over,\nno emergency", "E11": "E11 not 00\n/ admit if 10, space", "E12": "E12 emergency", "E13": "E13 travel time over",
    "X1": "X1 emergency", "X2": "X2 10", "X3": "X3 00", "X4": "X4 not 00", "X5": "X5 hold time over,\nno emergency", "X6": "X6 not 00",
    "X7": "X7 emergency", "X8": "X8 travel time over"}

def draw(fsm, positions, curves, size, limits, notes, rail=None):
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    from matplotlib.patches import FancyBboxPatch, PathPatch
    from matplotlib.path import Path
    plt.rcParams.update({"font.family": "DejaVu Sans", "svg.fonttype": "none", "svg.hashsalt": "parkcore"})
    fig, ax = plt.subplots(figsize=size)
    ax.set_xlim(limits[0], limits[1]); ax.set_ylim(limits[2], limits[3]); ax.set_aspect("equal"); ax.axis("off")
    W, H = 2.9, 1.15
    values = {r[0]: r[1:] for r in fsm["table"]}

    def border(center, toward):
        (x, y), (p, q) = center, toward
        dx, dy = p - x, q - y
        k = min(W / 2 / abs(dx) if dx else 1e9, H / 2 / abs(dy) if dy else 1e9)
        return x + dx * k, y + dy * k

    def arrow(points, color="#333333", style="-"):
        codes = [Path.MOVETO] + ([Path.LINETO] * (len(points) - 1) if len(points) != 3 or style == "--" else [Path.CURVE3, Path.CURVE3])
        ax.add_patch(PathPatch(Path(points, codes), fill=False, lw=1.5, ec=color, ls=style, zorder=1))
        (x0, y0), (x1, y1) = points[-2], points[-1]
        ax.annotate("", xy=(x1, y1), xytext=(x1 - (x1 - x0) * 1e-2, y1 - (y1 - y0) * 1e-2),
                    arrowprops=dict(arrowstyle="-|>", color=color, lw=1.5, mutation_scale=16, shrinkA=0, shrinkB=0), zorder=3)

    def label(x, y, text, color="#111111"):
        ax.text(x, y, text, ha="center", va="center", fontsize=9, color=color, zorder=4,
                bbox=dict(boxstyle="round,pad=0.15", fc="white", ec="none"))

    for row in fsm["rows"]:
        k, s, t = row[:3]
        if rail and k in rail["ids"]: continue
        c = curves[k]                             # kontrol noktası, etiket konumu, iki ucun kaydırmaları
        text = LABELS.get(k) or f"{k} {row[3][5:]}" + (f" / {row[5]}" if row[5].startswith("pass") else "")
        color = "#b00020" if k.startswith("F") else ("#b35900" if "emergency" == row[3] else "#333333")
        if s == t:
            x, y = positions[s]
            x += c.get("shift", 0)
            pts = [(x - 0.5, y + H / 2), (x, y + H / 2 + 1.8), (x + 0.5, y + H / 2)]
            if c.get("below"): pts = [(a, 2 * y - b) for a, b in pts]
            arrow(pts, color)
        else:
            (sx, sy), (tx, ty) = c.get("ends", ((0, 0), (0, 0)))
            a = (positions[s][0] + sx, positions[s][1] + sy); b = (positions[t][0] + tx, positions[t][1] + ty)
            ctrl = c.get("ctrl")
            if c.get("via"): arrow([a, *c["via"], b], color)
            elif ctrl: arrow([border(a, ctrl) if not (sx or sy) else a, ctrl, border(b, ctrl) if not (tx or ty) else b], color)
            else: arrow([a, b], color)
        label(*c["at"], text, color)
    if rail:                                      # bütün hata geçişleri ST_RESYNC'e giden tek bir çizgiyi paylaşır
        rx, ry = positions["ST_RESYNC"]
        for side in (-1, 1):
            xs = rail["x"] * side
            ids = [k for k in rail["ids"] if positions[next(r for r in fsm["rows"] if r[0] == k)[1]][0] * side > 0]
            top = max(positions[next(r for r in fsm["rows"] if r[0] == k)[1]][1] for k in ids)
            arrow([(xs, top), (xs, ry), (rx + side * W / 2, ry)], "#b00020", "--")
            for k in ids:
                row = next(r for r in fsm["rows"] if r[0] == k); x, y = positions[row[1]]
                ax.plot([x + side * W / 2, xs], [y, y], color="#b00020", ls="--", lw=1.5, zorder=1)
                label((x + side * W / 2 + xs) / 2, y + 0.28, f"{k} {row[3][5:]}", "#b00020")
    for s, (x, y) in positions.items():
        start = s == fsm["start"]
        ax.add_patch(FancyBboxPatch((x - W / 2, y - H / 2), W, H, boxstyle="round,pad=0,rounding_size=0.25",
                                    fc="#e8f0fb" if not start else "#fff4d6", ec="#1f3b63", lw=2.4 if start else 1.6, zorder=2))
        below = ""
        if fsm is ENTRY:
            denied = {"ST_DENIED": "1", "ST_OPEN": "*"}.get(s, "0")
            below = f"barrier {values[s][0]}   denied {denied}"
        elif fsm is EXIT: below = f"barrier {values[s][0]}"
        ax.text(x, y + (0.18 if below else 0), s, ha="center", va="center", fontsize=11, weight="bold", zorder=5)
        if below: ax.text(x, y - 0.26, below, ha="center", va="center", fontsize=9, zorder=5)
    x, y = positions[fsm["start"]]
    dx, dy = notes["reset"]
    ax.plot([x + dx], [y + dy], "o", color="black", ms=9, zorder=5)
    arrow([(x + dx, y + dy), border((x, y), (x + dx, y + dy))], "black")
    ax.text(x + dx + notes["reset_text"][0], y + dy + notes["reset_text"][1], "rst = 1, from every state", ha=notes.get("ha", "center"), va="center", fontsize=9)
    ax.text(limits[0] + 0.1, limits[3] - 0.15, f"{fsm['title']}: {fsm['name']}", fontsize=13, weight="bold", va="top")
    ax.text(limits[0] + 0.1, limits[2] + 0.1, notes["text"], fontsize=9, va="bottom", linespacing=1.5)
    OUT.mkdir(parents=True, exist_ok=True)
    for kind in ("svg", "png"):
        fig.savefig(OUT / f"{fsm['name']}.{kind}", dpi=170, bbox_inches="tight", metadata={"Date": None} if kind == "svg" else None)
    plt.close(fig)

def draw_all():
    gates = {"ST_CLOSED": (0, 0), "ST_OPEN": (7.2, 0), "ST_HOLD_OPEN": (14.4, 0), "ST_CLOSING": (7.2, 4.2)}
    common = "Sensor values are AB: 10 = only A active, 00 = zone clear. Filtered values. If several conditions are true, the order of the transition table decides."
    draw(ENTRY, {**gates, "ST_DENIED": (7.2, -4.4)}, {
        "E1": dict(via=[(-0.9, 6.0), (15.3, 6.0)], ends=((-0.9, 0.57), (0.9, 0.57)), at=(7.2, 6.0)),
        "E2": dict(at=(3.6, 0), ends=((1.45, 0), (-1.45, 0))),
        "E3": dict(ctrl=(1.9, -4.0), ends=((-0.3, -0.57), (-1.45, -0.2)), at=(1.75, -3.1)),
        "E5": dict(ctrl=(3.9, -1.5), ends=((-1.2, 0.57), (0.9, -0.57)), at=(3.6, -1.85)),
        "E6": dict(at=(6.4, -2.75), ends=((-0.8, 0.57), (-0.8, -0.57))),
        "E4": dict(ctrl=(14.4, -4.4), ends=((1.45, 0), (0, -0.57)), at=(12.9, -3.0)),
        "E7": dict(ctrl=(10.8, -0.9), ends=((1.45, -0.25), (-1.45, -0.25)), at=(10.8, -0.65)),
        "E9": dict(ctrl=(10.8, 0.95), ends=((-1.45, 0.25), (1.45, 0.25)), at=(10.8, 0.75)),
        "E8": dict(at=(8.1, -1.95), below=True, shift=0.75),
        "E10": dict(ctrl=(14.0, 4.2), ends=((0, 0.57), (1.45, 0.1)), at=(13.4, 3.3)),
        "E12": dict(ctrl=(11.0, 2.6), ends=((1.3, -0.57), (-1.0, 0.57)), at=(10.75, 2.2)),
        "E11": dict(at=(7.2, 2.2), ends=((0, -0.57), (0, 0.57))),
        "E13": dict(ctrl=(0.6, 4.2), ends=((-1.45, 0), (0, 0.57)), at=(1.9, 3.1)),
    }, (15.5, 11.5), (-2.0, 17.6, -6.6, 7.6), dict(reset=(2.0, -2.2), reset_text=(0, -0.35), ha="center",
        text="* entry_denied in ST_OPEN: 1 if unassigned, 10, no space and no emergency. unassigned = a vehicle arrived at the open arm without space.\n" + common))
    draw(EXIT, gates, {
        "X1": dict(via=[(-0.9, 6.0), (15.3, 6.0)], ends=((-0.9, 0.57), (0.9, 0.57)), at=(7.2, 6.0)),
        "X2": dict(at=(3.6, 0), ends=((1.45, 0), (-1.45, 0))),
        "X3": dict(ctrl=(10.8, -0.9), ends=((1.45, -0.25), (-1.45, -0.25)), at=(10.8, -0.65)),
        "X4": dict(ctrl=(10.8, 0.95), ends=((-1.45, 0.25), (1.45, 0.25)), at=(10.8, 0.62)),
        "X5": dict(ctrl=(14.0, 4.2), ends=((0, 0.57), (1.45, 0.1)), at=(13.4, 3.3)),
        "X7": dict(ctrl=(11.0, 2.6), ends=((1.3, -0.57), (-1.0, 0.57)), at=(10.75, 2.2)),
        "X6": dict(at=(7.2, 2.1), ends=((0, -0.57), (0, 0.57))),
        "X8": dict(ctrl=(0.6, 4.2), ends=((-1.45, 0), (0, 0.57)), at=(1.9, 3.1)),
    }, (15.5, 8), (-2.0, 17.6, -2.9, 7.6), dict(reset=(1.6, -1.7), reset_text=(0, -0.35), ha="center",
        text="A = inside, B = outside. The exit never refuses a vehicle.\n" + common))
    places = {"ST_CLEAR": (0, 0), "ST_RESYNC": (0, -6.2), "ST_AB_START": (-5.6, 3.4), "ST_AB_MIDDLE": (-7.0, 0), "ST_AB_END": (-5.6, -3.4),
              "ST_BA_START": (5.6, 3.4), "ST_BA_MIDDLE": (7.0, 0), "ST_BA_END": (5.6, -3.4)}
    curves = {"P1": dict(at=(0.75, -3.6), ends=((0.45, 0.57), (0.45, -0.57))), "F1": dict(at=(-0.8, -3.0), ends=((-0.45, -0.57), (-0.45, 0.57)))}
    for side, ids in ((-1, ("P2", "P5", "P4", "P7", "P6", "P9", "P8")), (1, ("P3", "P11", "P10", "P13", "P12", "P15", "P14"))):
        start, abort, fwd1, rev1, fwd2, rev2, done = ids
        m = lambda x, y: (x * side, y)
        curves[start] = dict(ctrl=m(1.9, 3.0), ends=(m(0.5, 0.57), m(-1.45, 0.15)), at=m(1.75, 2.35))
        curves[abort] = dict(ctrl=m(3.0, 0.9), ends=(m(-0.6, -0.57), m(1.45, 0.3)), at=m(3.35, 1.25))
        curves[fwd1] = dict(ctrl=m(7.6, 1.9), ends=(m(0.9, -0.57), m(0.5, 0.57)), at=m(7.55, 1.75))
        curves[rev1] = dict(ctrl=m(5.8, 1.6), ends=(m(-0.6, 0.57), m(0.2, -0.57)), at=m(5.75, 1.55))
        curves[fwd2] = dict(ctrl=m(7.6, -1.9), ends=(m(0.5, -0.57), m(0.9, 0.57)), at=m(7.55, -1.75))
        curves[rev2] = dict(ctrl=m(5.8, -1.6), ends=(m(0.2, 0.57), m(-0.6, -0.57)), at=m(5.75, -1.55))
        curves[done] = dict(ctrl=m(2.6, -2.2), ends=(m(-1.45, 0), m(0.9, -0.57)), at=m(2.85, -1.95))
    draw(PASSAGE, places, curves, (16.5, 11.5), (-10.6, 10.6, -8.4, 5.6), dict(reset=(3.2, -0.9), reset_text=(0.25, 0), ha="left",
        text="Sensor values are AB, filtered. Left: vehicle came from A. Right: from B. Solid: normal. Red: impossible change, seq_fault.\n"
             "P5, P11: turned back, no event. P7, P9, P13, P15: reversing. timeout never changes the state. Emergency has no effect."),
        rail=dict(ids=["F2", "F3", "F4", "F5", "F6", "F7"], x=9.9))

# ------------------------------------------------------------------ tablolar
def write_tables(source, behaviour, vivado):
    o = ["# FSM Tables", "",
         "Generated by `scripts/fsm_artifacts.py`; do not edit. Diagrams, tables and checks come from one specification in that script.",
         "", "Priority: `rst`, then the rows of a state from top to bottom. Without a true row the state stays. `AB` are the filtered sensors.", ""]
    for fsm in FSMS:
        edges, taken = behaviour[fsm["name"]]
        o += [f"## {fsm['title']}: `{fsm['name']}`", "", f"![{fsm['name']}]({fsm['name']}.svg)", "",
              f"Start and reset state: `{fsm['start']}`.", "",
              "| ID | From | To | Condition | Action | Taken in simulation |", "|---|---|---|---|---|---|"]
        for r in fsm["rows"]:
            o.append(f"| {r[0]} | `{r[1]}` | `{r[2]}` | {r[3]} | {r[5] or '-'} | {taken[r[0]]} |")
        o += ["", "| State | " + " | ".join(f"`{x}`" for x in fsm["outputs"]) + " |", "|---" * (len(fsm["outputs"]) + 1) + "|"]
        o += ["| `" + r[0] + "` | " + " | ".join(r[1:]) + " |" for r in fsm["table"]]
        o += ["", f"Check against the RTL: source {source[fsm['name']]}. {edges[0]} clock edges replayed, no difference ({edges[1]} edges with an injected unknown value skipped)."]
        if vivado:
            enc, rows = vivado[fsm["name"]]
            o += [f"Vivado FSM extraction (3 x 10): {len(rows)} states, encoding {enc}: " + ", ".join(f"`{s}` {b}" for s, b in rows) + "."]
        o.append("")
    (OUT / "FSM_TABLES.md").write_text("\n".join(o), encoding="utf-8", newline="\n")

if __name__ == "__main__":
    if "--out" in sys.argv:
        OUT = pathlib.Path(sys.argv[sys.argv.index("--out") + 1]).resolve()
    src = {f["name"]: check_source(f) for f in FSMS}
    beh = check_behaviour()
    viv = check_vivado()
    for f in FSMS:
        print(f"{f['name']}: source equal ({src[f['name']]}); {beh[f['name']][0][0]} clock edges equal; "
              f"{len(f['rows'])}/{len(f['rows'])} transitions taken; Vivado states {'equal' if viv else 'not checked'}")
    if "--check" not in sys.argv:
        draw_all()
        write_tables(src, beh, viv)
        print("written:", OUT.as_posix())
    print("FSM_CHECK PASSED")
