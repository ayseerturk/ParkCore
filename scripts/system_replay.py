"""parkcore_system'in yalnızca Verilog ile timing simülasyonu; bütün çıkışlar RTL'e karşı, geçici darbeler sayılır.

    python scripts/system_replay.py <klasör> [<klasör> ...]

Her klasör bir tasarımın synth/system_time_synth.{v,sdf} ve impl/system_time_impl.{v,sdf} dosyalarını içerir
ve sys_<floors>x<capacity>[_res] adını taşır (PK-008H ve PK-008I'de takip edilmeyen build/pk008i/system.tcl ile
üretildi; depoda bunun için bir betik yok). Uyarım, scripts/gate_replay.py'nin geçmiş olması gereken tb_gate_level'dan
kaydettiği uyarımdır. Seçenekler, hücre modelleri ve denetimler gate_replay.py'ninkilerdir; ilk argüman "vendor" ise
bunların yerine orijinal kütüphane hücreleri kullanılır.
"""
import os, re, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
import gate_replay as g
import toolpaths

GHDL = str(toolpaths.find_ghdl())
SOURCES = ('parkcore_pkg tick_generator input_conditioner passage_fsm occupancy_manager occupancy_status floor_allocator '
           'entry_gate_fsm exit_gate_fsm fault_manager parkcore_top entry_sign floor_guidance parkcore_system').split()


def expected(design):
    """Kaydedilmiş girişler için RTL çıkışları; çekirdek kısmı bir clock önceki netlist kaydına eşit olmalıdır."""
    name = os.path.basename(design)
    floors, capacity = re.search(r'sys_(\d+)x(\d+)', name).groups()
    mode = name.endswith('_res')
    source = os.path.join(g.OUT, 'sim_gate' + ('_res' if mode else '') + ('' if floors == '3' else f'_{floors}x{capacity}'))
    work = os.path.join(design, 'expected')
    shutil.rmtree(work, ignore_errors=True)
    os.makedirs(work)
    shutil.copy(source + '/stim.txt', work)
    shutil.copy(source + '/size.vh', work)
    shutil.copy(source + '/expect.txt', work + '/core.txt')
    edges = re.search(r'EDGES (\d+)', g.read(work + '/size.vh')).group(1)
    files = [f'{g.ROOT}/src/{s}.vhd' for s in SOURCES] + [f'{g.ROOT}/tb/gate/tb_system_record.vhd']
    text = ''
    for arguments in [['-a', '--std=08', f] for f in files] + [['--elab-run', '--std=08', 'tb_system_record', f'-gF={floors}',
                      f'-gC={capacity}', f'-gRES={str(mode).lower()}', f'-gEDGES={edges}', '--ieee-asserts=disable']]:
        r = subprocess.run([GHDL, *arguments], cwd=work, capture_output=True, text=True)
        text += r.stdout + r.stderr
        if r.returncode:
            return False, f'FAIL {name} RTL reference: {text[-300:]}'
    rows = g.read(work + '/expect.txt').split('\n')
    late = sum('U' in row for row in rows[30:])            # ilk 30 clock'tan sonra başlatılmamış değer: hata
    g.write(work + '/expect.txt', '\n'.join(row.replace('U', 'x') for row in rows))   # $readmemb U değerini tanımaz
    ok = f'RECORDED edges={edges} core_outputs_not_one_clock_later=0' in text and late == 0
    return ok, f'{"PASS" if ok else "FAIL"} {name} RTL reference: {re.search("RECORDED.*", text).group(0)} uninitialized_after_30_clocks={late}'


def replay(design, stage, vendor=False, period=10000, label=''):
    work = os.path.join(design, f'{stage}_{"vendor" if vendor else "own"}{label}')
    shutil.rmtree(work, ignore_errors=True)
    os.makedirs(work)
    source = os.path.join(design, stage, f'system_time_{stage}')
    netlist, sdf = g.read(source + '.v'), g.read(source + '.sdf')
    if not vendor:
        sdf, _ = g.convert_sdf(sdf)
    unmatched, cells = g.mismatch(netlist, sdf, 'parkcore_system')
    file_name = re.search(r'\$sdf_annotate\("(.*?)"', netlist).group(1)
    g.write(f'{work}/netlist.v', netlist)
    g.write(f'{work}/{file_name}', sdf)
    for f in ('stim.txt', 'expect.txt', 'size.vh'):
        shutil.copy(f'{design}/expected/{f}', work)
    for f in ('tb_system_replay.v', 'xsim_cell_models.v'):
        shutil.copy(f'{g.ROOT}/tb/gate/{f}', work)
    g.tool('xvlog', f'--relax -work work netlist.v {"" if vendor else "xsim_cell_models.v"} tb_system_replay.v -i . -log compile.log', work)
    g.tool('xelab', f'--debug typical --relax --mt 2 --maxdelay {g.OPTIONS} -generic_top "PERIOD={period}" -L work '
           '-L simprims_ver -L secureip --snapshot replay work.tb_system_replay work.glbl -log elaborate.log', work)
    g.tool('xsim', 'replay -R -log simulate.log', work)
    elaborate, log = g.read(f'{work}/elaborate.log'), g.read(f'{work}/simulate.log')
    find = lambda key: int((re.search(key + r'=(\d+)', log) or [0, -1])[1])
    sdf_ok = elaborate.count('43-3452') == 1 and g.OPTIONS in elaborate and unmatched == 0 and '10-9180' not in elaborate
    violations = len(re.findall(r'(?i)timing violation', log))
    ok = (sdf_ok and 'REPLAY_DONE' in log and find('compared_edges') > 1000 and find('different') == 0 and violations == 0
          and find('transients') == 0 and find('barrier_transients') == 0 and find('entry_arm_openings') > 3)
    return ok, (f'{"PASS" if ok else "FAIL"} {os.path.basename(design)} {stage} {"vendor cells" if vendor else "own cell models"}{label} period={period} cells={cells} '
                f'sdf={"ok" if sdf_ok else "NOT OK"} periods={find("compared_edges")} different={find("different")} timing_violations={violations} '
                f'transients={find("transients")} arm_transients={find("barrier_transients")} arm_openings={find("entry_arm_openings")} '
                f'latest_output_change={find("latest_output_change")}ps')


def main():
    arguments = sys.argv[1:]
    vendor = arguments[0] == 'vendor'
    designs = [os.path.abspath(a) for a in arguments[vendor:]]
    failures = 0
    with ThreadPoolExecutor(4) as pool:
        results = list(pool.map(expected, designs))
        for ok, text in results:
            print(text, flush=True)
            failures += not ok
        for ok, text in pool.map(lambda j: replay(*j, vendor=vendor), [(d, s) for d in designs for s in ('synth', 'impl')]):
            print(text, flush=True)
            failures += not ok
    print(f'SYSTEM REPLAY {"PASSED" if failures == 0 else "FAILED"}, failures {failures}')
    return 1 if failures else 0


if __name__ == '__main__':
    sys.exit(main())
