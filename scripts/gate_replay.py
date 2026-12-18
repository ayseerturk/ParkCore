"""Yalnızca Verilog ile, XSim 2022.2'nin gerçekten uyguladığı gecikmelerle gate-level timing simülasyonu.

    python scripts/gate_replay.py               12 netlist'in hepsi, sonra negatif kontroller
    python scripts/gate_replay.py sim_gate_res  tek bir simülasyon seti

scripts/verify_vivado_project.tcl'in vivado/core_gate/core_gate.sim altında ürettiği simülasyonlar gerekir.
Adımlar: 1. fonksiyonel netlist'i tb_gate_level ile çalıştır (VHDL, kendi kendini denetler), girişleri ve çıkışları kaydet,
2. timing simülasyonunun netlist'ini ve SDF'ini kopyala; SDF'teki CARRY4 girdilerini tb/gate/xsim_cell_models.v
içindeki skaler timing hücresi için yeniden adlandır (hiçbir değer değişmez), 3. Vivado'nun kendi kullandığı seçeneklerle
yeniden oynat, 4. her clock periyodunda bütün çıkışları karşılaştır. Vivado dosyaları ve üretici kütüphanesi yalnızca okunur.
Sonuç build/gate_replay/result.txt dosyasına yazılır. Çıkış kodu yalnızca her şey istendiği gibi davrandıysa 0'dır.
"""
import os, re, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.environ.get('VIVADO_BIN', r'C:\Xilinx\Vivado\2022.2\bin')
OUT = os.path.join(ROOT, 'build', 'gate_replay')
SIZES = {'sim_gate': (3, 10), 'sim_gate_res': (3, 10), 'sim_gate_5x16': (5, 16), 'sim_gate_res_5x16': (5, 16),
         'sim_gate_16x255': (16, 255), 'sim_gate_res_16x255': (16, 255)}
# Vivado'nun her timing simülasyonuna eklediğinin tam olarak aynısı (tclapp/xilinx/xsim/sim.tcl)
OPTIONS = '-transport_int_delays -pulse_r 0 -pulse_int_r 0 -pulse_e 0 -pulse_int_e 0'
INPUTS = 'rst emergency alarm_ack a b'.split()
OUTPUTS = ('entry_open exit_open denied assigned_valid full count_valid alarm assigned total transit floors '
           'percent level flags').split()


def tool(name, arguments, folder):
    """Kendi gizli konsolu: Vivado araçları yönlendirilmiş çıktıyla güvenilir çalışmaz (TOOLCHAIN_NOTES.md)."""
    env = dict(os.environ)
    env.pop('NoDefaultCurrentDirectoryInExePath', None)
    info = subprocess.STARTUPINFO()
    info.dwFlags |= subprocess.STARTF_USESHOWWINDOW
    info.wShowWindow = 0
    subprocess.run(f'{BIN}\\{name}.bat {arguments}', cwd=folder, env=env, startupinfo=info,
                   creationflags=subprocess.CREATE_NEW_CONSOLE)


def read(path):
    if not os.path.exists(path):
        return ''
    with open(path) as f:
        return f.read()


def write(path, text):
    with open(path, 'w', newline='\n') as f:
        f.write(text)


def record(name):
    """Fonksiyonel simülasyon -> uyarım, beklenen çıkışlar ve boyutlar. VHDL testinin kendisi geçmelidir."""
    folder = os.path.join(OUT, name)
    os.makedirs(folder, exist_ok=True)
    source = os.path.join(ROOT, 'vivado', 'core_gate', 'core_gate.sim', name, 'synth', 'func', 'xsim')
    base = folder.replace('\\', '/')
    for old in ('record.vcd', 'record.log'):
        if os.path.exists(f'{folder}/{old}'):
            os.remove(f'{folder}/{old}')
    signals = ' '.join(['clk'] + INPUTS + OUTPUTS)
    write(f'{folder}/record.tcl', f'catch {{\nopen_vcd {base}/record.vcd\nforeach s {{{signals}}} '
          '{ log_vcd [get_objects /tb_gate_level/$s] }\nrun all\n} m\ncatch {close_vcd}\nquit\n')
    tool('xsim', f'tb_gate_level_func_synth -tclbatch {base}/record.tcl -log {base}/record.log', source)
    log = read(f'{folder}/record.log')
    passed = log.count('TEST_PASSED: ') == 1 and 'CHECK_FAILED' not in log

    names, width, changes, depth, now = {}, {}, {}, 0, 0
    for line in read(f'{folder}/record.vcd').splitlines():
        word = line.split()
        if not word:
            continue
        if word[0] == '$scope':
            depth += 1
        elif word[0] == '$upscope':
            depth -= 1
        elif word[0] == '$var' and depth == 1:
            names[word[3]], width[word[4]], changes[word[4]] = word[4], int(word[2]), []
        elif line[0] == '#':
            now = int(line[1:])
        elif line[0] in '01xzXZ' and names.get(line[1:].strip()):
            changes[names[line[1:].strip()]].append((now, line[0].lower()))
        elif line[0] == 'b' and names.get(word[1]):
            n, v = names[word[1]], word[0][1:].lower()
            changes[n].append((now, v.rjust(width[n], '0' if v[0] in '01' else v[0])))

    def sample(signals, times):                        # her zamandan hemen önce geçerli olan değerler
        position, rows = {s: 0 for s in signals}, []
        for t in times:
            row = ''
            for s in signals:
                while position[s] < len(changes[s]) and changes[s][position[s]][0] < t:
                    position[s] += 1
                row += changes[s][position[s] - 1][1] if position[s] else '0' * width[s]
            rows.append(row)
        return rows

    edges = [t for t, v in changes['clk'] if v == '1' and t > 0]
    times = sorted({t for s in INPUTS for t, _ in changes[s]})
    expected = sample(OUTPUTS, edges)
    write(f'{folder}/stim.txt', ''.join(f'{t} {v}\n' for t, v in zip(times, sample(INPUTS, [t + 1 for t in times]))))
    write(f'{folder}/expect.txt', '\n'.join(expected) + '\n')
    floors = SIZES[name][0]
    write(f'{folder}/size.vh', f"`define FLOORS {floors}\n`define TW {width['total']}\n"
          f"`define FW {width['floors'] // floors}\n`define IW {width['assigned']}\n`define EDGES {len(edges)}\n"
          f"`define OW {len(expected[0])}\n`define STIMS {len(times)}\n")
    unknown = sum('x' in row or 'z' in row for row in expected[25:])
    ok = passed and unknown == 0 and len(edges) > 1000
    return ok, f'{name} functional reference: {"PASS" if ok else "FAIL"} clock_periods={len(edges)} unknown={unknown}'


def convert_sdf(text):
    """CARRY4 hücresi x'in S[2]'si -> x/t'nin S2'si; yol ve wire girdilerinde. Gecikme değerlerine dokunulmaz."""
    blocks, carry = [], set()
    for block in re.split(r'(?m)^(?=\(CELL)', text):
        if '"CARRY4"' in block:
            cell = re.search(r'\(INSTANCE (.*)\)', block).group(1)
            carry.add(cell)
            block = block.replace('"CARRY4"', '"carry4_timing"').replace(f'(INSTANCE {cell})', f'(INSTANCE {cell}/t)')
            block = re.sub(r'(?<= )(S|DI|O|CO)\[(\d)\]', r'\1\2', block)
        blocks.append(block)

    def pin(match):
        cell, name = match.group(0).rsplit('/', 1)
        return f"{cell}/t/{re.sub(r'[][]', '', name)}" if cell in carry else match.group(0)
    result = re.sub(r'(?m)^ *\(INTERCONNECT .*$',
                    lambda line: re.sub(r'(?<= )\S+/\S+', pin, line.group(0)), ''.join(blocks))
    assert re.findall(r'\([-\d.:]+\)', result) == re.findall(r'\([-\d.:]+\)', text), 'a delay value changed'
    return result, len(carry)


def mismatch(netlist, sdf, top='parkcore_top'):
    """Yalnızca netlist'te ya da yalnızca SDF dosyasında olan hücreler. XSim iki durumda da başarı bildirir."""
    plain = lambda n: n.replace('\\', '')
    modules = {m.group(1): m.group(0) for m in re.finditer(r'(?ms)^module (\w+).*?^endmodule', netlist)}
    found, todo = set(), [(top, '')]
    while todo:
        module, prefix = todo.pop()
        for kind, name in re.findall(r'(?m)^  (\w+) (?:#\([^;]*?\)\s*)?(\\\S+|\w+) *\n\s*\(\.', modules[module]):
            if kind in modules:
                todo.append((kind, prefix + plain(name) + '/'))
            elif kind not in ('GND', 'VCC'):
                found.add(prefix + plain(name))
    timed = {re.sub(r'/t$', '', plain(i)) for i in re.findall(r'\(INSTANCE (\S+)\)', sdf)}
    wires = {re.sub(r'(/t)?/[^/]+$', '', plain(pin)) for pair in re.findall(r'\(INTERCONNECT (\S+) (\S+)', sdf)
             for pin in pair if '/' in pin}
    return len(found ^ timed) + len(wires - found), len(found)


def replay(name, stage, label='', period=10000, corner='max', options=OPTIONS, change=None):
    """Tek bir timing simülasyonu. change(netlist, sdf) -> (netlist, sdf) negatif kontrol için bir hata enjekte eder."""
    folder = os.path.join(OUT, f'{name}_{stage}{"_" + label if label else ""}')
    shutil.rmtree(folder, ignore_errors=True)
    os.makedirs(folder)
    source = os.path.join(ROOT, 'vivado', 'core_gate', 'core_gate.sim', name, stage, 'timing', 'xsim', f'tb_gate_level_time_{stage}')
    netlist = read(source + '.v')
    sdf, _ = convert_sdf(read(source + '.sdf'))
    file_name = re.search(r'\$sdf_annotate\("(.*?)"', netlist).group(1)
    if change:
        netlist, sdf = change(netlist, sdf)
    unmatched, cells = mismatch(netlist, sdf)
    write(f'{folder}/netlist.v', netlist)
    write(f'{folder}/{file_name}', sdf)
    for f in ('stim.txt', 'expect.txt', 'size.vh'):
        shutil.copy(os.path.join(OUT, name, f), folder)
    for f in ('tb_gate_replay.v', 'xsim_cell_models.v'):
        shutil.copy(os.path.join(ROOT, 'tb', 'gate', f), folder)
    tool('xvlog', '--relax -work work netlist.v xsim_cell_models.v tb_gate_replay.v -i . -log compile.log', folder)
    tool('xelab', f'--debug typical --relax --mt 2 --{corner}delay {options} -generic_top "PERIOD={period}" -L work '
         '-L simprims_ver -L secureip --snapshot replay work.tb_gate_replay work.glbl -log elaborate.log', folder)
    tool('xsim', 'replay -R -log simulate.log', folder)
    elaborate, log = read(f'{folder}/elaborate.log'), read(f'{folder}/simulate.log')
    r = re.search(r'compared_edges=(\d+) different=(\d+)', log)
    latest = re.search(r'latest_output_change=(\d+)', log)
    annotated = (elaborate.count('43-3452') == 1 and not re.search(r'(?i)(warning|error)[^\n]*sdf', elaborate)
                 and '10-9180' not in elaborate and options in elaborate and unmatched == 0)
    result = {'periods': int(r.group(1)) if r else 0, 'different': int(r.group(2)) if r else -1,
              'latest': int(latest.group(1)) if latest else -1, 'annotated': annotated, 'unmatched': unmatched,
              'violations': len(re.findall(r'(?i)timing violation', log)), 'done': 'REPLAY_DONE' in log}
    result['clean'] = (annotated and result['done'] and result['periods'] > 1000 and result['different'] == 0
                       and result['violations'] == 0)
    result['text'] = (f"{name} {stage} {label or 'standard'} period={period} {corner} cells={cells} without_sdf_match={unmatched} "
                      f"sdf={'ok' if annotated else 'NOT OK'} periods={result['periods']} different={result['different']} "
                      f"latest_output_change={result['latest']}ps timing_violations={result['violations']}")
    return result


# Negatif kontroller için hatalar: her biri bulunmalıdır
def wrong_lut(netlist, sdf):
    """Çıkışı önemli olabilecek ilk LUT6'nın bir bitini ters çevirir: netlist'in fonksiyonu değişir."""
    m = list(re.finditer(r"\.INIT\(64'h([0-9A-F]{16})\)", netlist))[5]
    value = int(m.group(1), 16) ^ (2 ** 64 - 1)
    return netlist[:m.start(1)] + f'{value:016X}' + netlist[m.end(1):], sdf


def slow_wire(netlist, sdf):
    """Toplam sayının bir wire'ı 12 ns alır: bir sonraki clock kenarından daha geç."""
    m = next(re.finditer(r'(\(INTERCONNECT occupancy/total_reg\S*/Q \S+ )\(.*\)\)', sdf))
    return netlist, sdf[:m.start()] + m.group(1) + '(12000.0:12000.0:12000.0) (12000.0:12000.0:12000.0))' + sdf[m.end():]


def lost_cell(netlist, sdf):
    """Netlist'te hücresi olmayan bir SDF girdisi."""
    return netlist, sdf.replace('(INSTANCE occupancy/', '(INSTANCE occupancy_missing/', 1)


def main():
    wanted = sys.argv[1:] or list(SIZES)
    os.makedirs(OUT, exist_ok=True)
    lines, failures = [], 0

    def report(ok, text):
        nonlocal failures
        failures += not ok
        lines.append(text)
        print(text, flush=True)

    with ThreadPoolExecutor(3) as pool:
        for ok, text in pool.map(record, wanted):
            report(ok, text)
        jobs = [(n, s) for n in sorted(wanted, key=lambda n: -SIZES[n][1]) for s in ('impl', 'synth')]
        for r in pool.map(lambda j: replay(*j), jobs):
            report(r['clean'], f"{'PASS' if r['clean'] else 'FAIL'} {r['text']}")
        if 'sim_gate_res_16x255' in wanted:
            n = 'sim_gate_res_16x255'
            for r in pool.map(lambda j: replay(n, 'impl', **j), [
                    dict(label='min_delays', corner='min'), dict(label='no_pulse_options', options='-transport_int_delays')]):
                report(r['clean'], f"{'PASS' if r['clean'] else 'FAIL'} {r['text']}")
            # Bir kontrol ancak simülasyonu sonuna kadar çalıştıysa ve hedeflenen denetim hatayı bulduysa sayılır
            controls = [(dict(label='control_5ns_clock', period=5000), lambda r: r['violations'] > 0 and r['different'] > 0),
                        (dict(label='control_wrong_lut', change=wrong_lut), lambda r: r['different'] > 0),
                        (dict(label='control_slow_wire', change=slow_wire), lambda r: r['different'] > 0),
                        (dict(label='control_lost_cell', change=lost_cell), lambda r: r['unmatched'] > 0)]
            for (_, found), r in zip(controls, pool.map(lambda c: replay(n, 'impl', **c[0]), controls)):
                ok = r['done'] and r['periods'] > 1000 and found(r)
                report(ok, f"{'FOUND' if ok else 'NOT DETECTED'} {r['text']}")
    report(True, f'GATE REPLAY {"PASSED" if failures == 0 else "FAILED"}, failures {failures}')
    write(os.path.join(OUT, 'result.txt'), '\n'.join(lines) + '\n')
    return 1 if failures else 0


if __name__ == '__main__':
    sys.exit(main())
