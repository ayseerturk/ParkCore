"""Gate-level timing simülasyonunun hücre modellerini denetler (tb/gate/xsim_cell_models.v).

    python scripts/gate_cell_check.py

1. Fonksiyon: kendi LUT1, LUT2, LUT3 ve CARRY4 modellerimiz kütüphane hücrelerine karşı; her INIT değeri, her giriş 0, 1, x, z.
2. Gecikme: ParkCore netlist'lerindeki her hücre tipini içeren tek bir yonga. Her wire ve her yol, Vivado'nun yazdığı gibi
   yazılmış bir SDF dosyasında kendine ait rastgele bir gecikme alır; çıkışa varış 1 ps hassasiyetle wire + yol olmalıdır.
   Kütüphane hücreleriyle aynı yonga, XSim 2022.2'nin kendi modellerimiz olmadan ne yaptığını gösterir.
3. Flip-flop: D ve C'deki wire gecikmeleri ile tam setup ve hold penceresi.
4. Kütüphanesiz ve SDF'siz standart Verilog: bir primitive'in arkasında ve bir assign'ın arkasında yol gecikmesi.
Sonuç: build/gate_cell_check/result.txt. Kendi modellerimiz tam doğruysa çıkış kodu 0'dır.
"""
import os, random, re, sys
from gate_replay import OPTIONS, ROOT, convert_sdf, read, tool, write

OUT = os.path.join(ROOT, 'build', 'gate_cell_check')
MODELS = read(os.path.join(ROOT, 'tb', 'gate', 'xsim_cell_models.v'))


def simulate(name, verilog, sdf='', options=OPTIONS):
    folder = os.path.join(OUT, name)
    os.makedirs(folder, exist_ok=True)
    for log in ('elaborate.log', 'simulate.log'):
        if os.path.exists(f'{folder}/{log}'):
            os.remove(f'{folder}/{log}')
    write(f'{folder}/tb.v', verilog)
    write(f'{folder}/tb.sdf', sdf)
    glbl = os.path.join(os.environ.get('VIVADO_BIN', r'C:\Xilinx\Vivado\2022.2\bin'), '..', 'data', 'verilog', 'src', 'glbl.v')
    tool('xvlog', f'--relax -work work tb.v "{os.path.normpath(glbl)}" -log compile.log', folder)
    tool('xelab', f'--debug typical --relax --maxdelay {options} -L work -L simprims_ver -L secureip '
         '--snapshot s work.tb work.glbl -log elaborate.log', folder)
    tool('xsim', 's -R -log simulate.log', folder)
    elaborate = read(f'{folder}/elaborate.log')
    assert options in elaborate and (not sdf or elaborate.count('43-3452') == 1), 'options or SDF missing'
    return read(f'{folder}/simulate.log')


def function_check():
    own = re.sub(r'(?m)^module (LUT1|LUT2|LUT3|CARRY4)\b', r'module own_\1', MODELS)
    log = simulate('function', own + '''
module tb;
  function v(input [1:0] k); v = k == 0 ? 1'b0 : k == 1 ? 1'b1 : k == 2 ? 1'bx : 1'bz; endfunction
  integer wrong = 0, checks = 0, i; reg i0, i1, i2, ci, cy; reg [3:0] s, d;
  wire [3:0] a1, b1; wire [15:0] a2, b2; wire [255:0] a3, b3; wire [3:0] co, o, co2, o2;
  genvar g; generate
    for (g = 0; g < 4; g = g + 1)   begin : g1 LUT1 #(.INIT(g)) a (a1[g], i0);         own_LUT1 #(.INIT(g)) b (b1[g], i0); end
    for (g = 0; g < 16; g = g + 1)  begin : g2 LUT2 #(.INIT(g)) a (a2[g], i0, i1);     own_LUT2 #(.INIT(g)) b (b2[g], i0, i1); end
    for (g = 0; g < 256; g = g + 1) begin : g3 LUT3 #(.INIT(g)) a (a3[g], i0, i1, i2); own_LUT3 #(.INIT(g)) b (b3[g], i0, i1, i2); end
  endgenerate
  CARRY4 c (.CO(co), .O(o), .CI(ci), .CYINIT(cy), .DI(d), .S(s));
  own_CARRY4 e (.CO(co2), .O(o2), .CI(ci), .CYINIT(cy), .DI(d), .S(s));
  initial begin
    #200000;
    for (i = 0; i < 64; i = i + 1) begin
      i0 = v(i[1:0]); i1 = v(i[3:2]); i2 = v(i[5:4]); #1000;
      checks = checks + 276;
      if (a1 !== b1 || a2 !== b2 || a3 !== b3) begin wrong = wrong + 1; $display("WRONG LUT %b%b%b", i2, i1, i0); end
    end
    for (i = 0; i < 1048576; i = i + 1) begin
      s = {v(i[1:0]), v(i[3:2]), v(i[5:4]), v(i[7:6])}; d = {v(i[9:8]), v(i[11:10]), v(i[13:12]), v(i[15:14])};
      cy = v(i[17:16]); ci = v(i[19:18]); #1000;
      checks = checks + 1;
      if (co !== co2 || o !== o2) begin wrong = wrong + 1; if (wrong < 5) $display("WRONG CARRY4 s=%b d=%b cy=%b ci=%b", s, d, cy, ci); end
    end
    $display("CHECKED %0d wrong=%0d", checks, wrong); $finish;
  end
endmodule
''')
    return 'CHECKED 1066240 wrong=0' in log, 'function, own models against library: ' + ' '.join(re.findall(r'CHECKED.*|WRONG.*', log)[:6])


def delay_chip():
    """Netlist, SDF ve test listesi: (giriş, çıkış, beklenen gecikme, ad, önceden 1 olan girişler)."""
    r = random.Random(7)
    drivers, wires, cells, body, tests = [], [], [], [], []

    def pin(cell, name, low, high):
        k, w = len(drivers), r.randrange(low, high)
        drivers.append(f'  drv d{k} (.I(x[{k}]), .O(n{k}));')
        wires.append(f'      (INTERCONNECT d{k}/O {cell}/{name} ({w}.0:{w}.0:{w}.0) ({w}.0:{w}.0:{w}.0))\n')
        return k, w

    def entry(kind, name, paths):
        cells.append(f'(CELL \n  (CELLTYPE "{kind}")\n  (INSTANCE {name})\n  (DELAY \n    (PATHPULSE (50.0))\n    (ABSOLUTE \n'
                     + ''.join(f'      (IOPATH {a} {b} ({d}.0:{d}.0:{d}.0) ({d}.0:{d}.0:{d}.0))\n' for a, b, d in paths)
                     + '    )\n  )\n)\n')

    out = 0
    for n in range(1, 7):                              # parite: her giriş değişikliği çıkışa ulaşır
        kind, name, paths, nets = f'LUT{n}', f'lut{n}', [], []
        for i in range(n):
            k, w = pin(name, f'I{i}', 200, 1500)
            d = r.randrange(40, 130)
            paths.append((f'I{i}', 'O', d))
            nets.append(f'.I{i}(n{k})')
            tests.append((k, out, w + d, f'{kind} I{i}->O', []))
        entry(kind, name, paths)
        parity = sum((bin(a).count('1') & 1) << a for a in range(2 ** n))
        body.append(f"  {kind} #(.INIT({2 ** n}'h{parity:x})) {name} ({', '.join(nets)}, .O(y[{out}]));")
        out += 1
    for kind in ('MUXF7', 'MUXF8'):
        (k0, w0), (k1, w1), (ks, ws) = (pin(kind.lower(), p, 200, 900) for p in ('I0', 'I1', 'S'))
        d0, d1, ds = (r.randrange(100, 300) for _ in range(3))
        entry(kind, kind.lower(), [('I0', 'O', d0), ('I1', 'O', d1), ('S', 'O', ds)])
        body.append(f'  {kind} {kind.lower()} (.I0(n{k0}), .I1(n{k1}), .S(n{ks}), .O(y[{out}]));')
        tests += [(k0, out, w0 + d0, f'{kind} I0->O', []), (k1, out, w1 + d1, f'{kind} I1->O', [ks]),
                  (ks, out, ws + ds, f'{kind} S->O', [k1])]
        out += 1
    pins = {p: pin('carry', p, 10, 1500) for p in
            ['CI', 'CYINIT'] + [f'S[{i}]' for i in range(4)] + [f'DI[{i}]' for i in range(4)]}
    paths = []
    for p, (k, w) in pins.items():
        bit = int(p[-2]) if '[' in p else 0
        for q in range(4):
            for port in ('O', 'CO'):
                if q > bit or q == bit and not (p[0] == 'D' and port == 'O'):
                    d = r.randrange(150, 700)
                    paths.append((p, f'{port}[{q}]', d))
                    # diğer S pinleri 1'dir; böylece bir değişiklik zincir boyunca ilerler
                    before = [pins[f'S[{i}]'][0] for i in range(4) if p[0] == 'C' or i != bit]
                    if p[0] == 'S':
                        before.append(pins['CYINIT'][0])
                    tests.append((k, out + q + (4 if port == 'CO' else 0), w + d, f'CARRY4 {p}->{port}[{q}]', before))
    r.shuffle(paths)                                   # girdilerin sırası hakkında bir kural yok
    entry('CARRY4', 'carry', paths)
    vector = lambda p: ', '.join(f"n{pins[f'{p}[{i}]'][0]}" for i in (3, 2, 1, 0))
    body.append(f"  CARRY4 carry (.CI(n{pins['CI'][0]}), .CYINIT(n{pins['CYINIT'][0]}), .S({{{vector('S')}}}), "
                f".DI({{{vector('DI')}}}), .O(y[{out + 3}:{out}]), .CO(y[{out + 7}:{out + 4}]));")
    out += 8
    for kind, port, init in (('FDRE', 'R', 0), ('FDSE', 'S', 1)):
        (k, w), d = pin(kind.lower(), 'C', 50, 400), r.randrange(200, 400)
        entry(kind, kind.lower(), [('C', 'Q', d)])
        body.append(f"  {kind} #(.INIT(1'b{init})) {kind.lower()} (.C(n{k}), .CE(1'b1), .D(1'b{1 - init}), .{port}(1'b0), .Q(y[{out}]));")
        tests.append((k, out, w + d, f'{kind} C->Q', []))
        out += 1
    n = len(drivers)
    calls = '\n'.join(f"    t({j}, {k}, {o}, {n}'b{sum(1 << b for b in before):b});" for j, (k, o, _, _, before) in enumerate(tests))
    netlist = f'''`timescale 1 ps / 1 ps
module drv (input I, output O); assign O = I; endmodule
module chip (input [{n - 1}:0] x, output [{out - 1}:0] y);
  initial $sdf_annotate("tb.sdf",,,,"tool_control");
  wire {", ".join(f"n{i}" for i in range(n))};
''' + '\n'.join(drivers + body) + f'''
endmodule
module tb;
  reg [{n - 1}:0] x = 0; wire [{out - 1}:0] y; time start, last [0:{out - 1}];
  chip dut (x, y);
  genvar g; generate for (g = 0; g < {out}; g = g + 1) begin : w always @(y[g]) last[g] = $time; end endgenerate
  task t(input integer id, input integer i, input integer o, input [{n - 1}:0] before); begin
    x = before; #20000; start = $time; last[o] = start; x[i] = ~x[i]; #10000;
    $display("M %0d %0d", id, last[o] - start);
  end endtask
  initial begin
    #200000;
{calls}
    $finish;
  end
endmodule
'''
    sdf = ('(DELAYFILE \n(SDFVERSION "3.0" )\n(DIVIDER /)\n(TIMESCALE 1ps)\n' + ''.join(cells)
           + '(CELL \n  (CELLTYPE "chip")\n  (INSTANCE )\n  (DELAY \n    (ABSOLUTE \n' + ''.join(wires) + '    )\n  )\n)\n)\n')
    return netlist, sdf, tests


def delay_check(own):
    netlist, sdf, tests = delay_chip()
    if own:
        netlist, sdf = netlist + MODELS, convert_sdf(sdf)[0]
    log = simulate('delay_own' if own else 'delay_library', netlist, sdf)
    measured = {int(a): int(b) for a, b in re.findall(r'(?m)^M (\d+) (\d+)', log)}
    wrong = [f'    {name}: SDF {want} ps, measured {measured.get(j)} ps'
             for j, (_, _, want, name, _) in enumerate(tests) if measured.get(j) != want]
    return not wrong, (f'delay, {"own models" if own else "library cells"}: {len(tests) - len(wrong)} of {len(tests)} '
                       'wire + path delays exact' + ''.join('\n' + w for w in wrong))


def flip_flop_check():
    """Wire'lar 700 ps (D) ve 300 ps (C), setup 100, hold 60: D clock ile 400'de buluşur, 345-495 arasında ihlal."""
    log = simulate('flip_flop', '''`timescale 1 ps / 1 ps
module drv (input I, output O); assign O = I; endmodule
module chip (input a, input ck, output q); wire d, c;
  initial $sdf_annotate("tb.sdf",,,,"tool_control");
  drv da (.I(a), .O(d)); drv dc (.I(ck), .O(c));
  FDRE #(.INIT(1'b0)) f (.C(c), .CE(1'b1), .R(1'b0), .D(d), .Q(q));
endmodule
module tb; reg a = 0, ck = 0; wire q; integer e; reg old = 1'bx; chip u (a, ck, q);
 initial begin #200000;
  for (e = 200; e <= 800; e = e + 5) begin a = 0; #5000 ck = 1; #5000 ck = 0; #5000;
    a = 1; #(e) ck = 1; #3000; if (q !== old) $display("M %0d %b", e, q); old = q; ck = 0; #5000; end
  $finish; end
endmodule
''', '''(DELAYFILE 
(SDFVERSION "3.0" )
(DIVIDER /)
(TIMESCALE 1ps)
(CELL 
  (CELLTYPE "FDRE")
  (INSTANCE f)
  (DELAY 
    (ABSOLUTE 
      (IOPATH C Q (303.0:303.0:303.0) (303.0:303.0:303.0))
    )
  )
    (TIMINGCHECK
      (SETUPHOLD (posedge D) (posedge C) (100.0:100.0:100.0) (60.0:60.0:60.0))
      (SETUPHOLD (negedge D) (posedge C) (100.0:100.0:100.0) (60.0:60.0:60.0))
    )
)
(CELL 
  (CELLTYPE "chip")
  (INSTANCE )
  (DELAY 
    (ABSOLUTE 
      (INTERCONNECT da/O f/D (700.0:700.0:700.0) (700.0:700.0:700.0))
      (INTERCONNECT dc/O f/C (300.0:300.0:300.0) (300.0:300.0:300.0))
    )
  )
)
)
''')
    taken = re.findall(r'(?m)^M (\d+) 1', log)
    violations = len(re.findall('Timing violation', log))
    return taken == ['400'] and violations == 31, f'flip-flop: new value taken from {taken} ps (must 400), {violations} setup/hold violations in 5 ps steps (must 31)'


def plain_verilog():
    log = simulate('plain', '''`timescale 1 ps / 1 ps
primitive same (o, i); output o; input i; table 0 : 0; 1 : 1; endtable endprimitive
module direct (input i, output o);         same u (o, i);               specify (i => o) = 500; endspecify endmodule
module behind (input i, output o); wire w; same u (w, i); assign o = w; specify (i => o) = 500; endspecify endmodule
module tb;
  reg i = 0; wire a, b; time t;
  direct d (i, a);  behind e (i, b);
  always @(a) if (t > 0) $display("M primitive drives the output: %0t ps", $time - t);
  always @(b) if (t > 0) $display("M assign drives the output: %0t ps", $time - t);
  initial begin t = 0; #5000 t = $time; i = 1; #5000 $finish; end
endmodule
''')
    return True, 'standard Verilog, path delay 500 ps in the source: ' + '; '.join(sorted(re.findall(r'(?m)^M (.*)', log)))


if __name__ == '__main__':
    os.makedirs(OUT, exist_ok=True)
    results = [function_check(), delay_check(True), flip_flop_check()]
    information = [delay_check(False), plain_verilog()]
    ok = all(r[0] for r in results)
    text = '\n'.join([('PASS ' if r[0] else 'FAIL ') + r[1] for r in results] + ['INFO ' + r[1] for r in information]
                     + [f'GATE CELL CHECK {"PASSED" if ok else "FAILED"}']) + '\n'
    write(os.path.join(OUT, 'result.txt'), text)
    print(text)
    sys.exit(0 if ok else 1)
