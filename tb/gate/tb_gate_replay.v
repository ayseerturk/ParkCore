`timescale 1 ps / 1 ps
`include "size.vh"
// tb_gate_level'ın uyarımını, simülasyonda hiç VHDL olmadan bir timing netlist'i üzerinde yeniden oynatır;
// çünkü Vivado timing simülasyonunu yalnızca Verilog için destekler (UG900). tb_gate_level FONKSİYONEL
// netlist'i denetler; onun kaydettiği çıkışlar beklenen değerlerdir. BÜTÜN çıkışlar her clock periyodunda,
// bir sonraki yükselen kenardan 1 ps önce karşılaştırılır. !== bilinmeyen değerleri de bulur. latest_output_change,
// yükselen kenardan bir çıkış değişikliğine kadar geçen en uzun süredir; statik timing analizindeki register-çıkış
// gecikmesiyle karşılaştırılabilir. size.vh, stim.txt ve expect.txt dosyalarını scripts/gate_replay.py yazar.
module tb_gate_replay;
  parameter PERIOD = 10000;
  localparam Z = `FLOORS + 2;
  reg clk = 0;  reg rst, emergency, alarm_ack;  reg [Z-1:0] a, b;
  wire eo, xo, den, av, full, cv, al;  wire [`IW-1:0] af;  wire [`TW-1:0] tot, tr;
  wire [`FLOORS*`FW-1:0] fl;  wire [6:0] pc;  wire [1:0] lv;  wire [5:0] fg;
  wire [`OW-1:0] got = {eo, xo, den, av, full, cv, al, af, tot, tr, fl, pc, lv, fg};
  reg [`OW-1:0] want [0:`EDGES-1];
  reg [2*Z+2:0] v;
  integer fs, n, i, code, compared = 0, wrong = 0, wrong_floor = 0;  time t, at;

  parkcore_top dut (.clk(clk), .rst(rst), .entry_sensor_a(a[0]), .entry_sensor_b(b[0]),
    .exit_sensor_a(a[1]), .exit_sensor_b(b[1]), .floor_sensor_a(a[Z-1:2]), .floor_sensor_b(b[Z-1:2]),
    .emergency(emergency), .alarm_ack(alarm_ack), .entry_barrier_open(eo), .exit_barrier_open(xo),
    .entry_denied(den), .assigned_floor(af), .assigned_valid(av), .total_count(tot), .floor_counts(fl),
    .transit_count(tr), .occupancy_percent(pc), .occupancy_level(lv), .garage_full(full),
    .count_valid(cv), .alarm(al), .fault_flags(fg));

  time edge_time = 0;  integer latest = 0;
  always @(posedge clk) edge_time = $time;
  always @(got) if (i > 25 && i < `EDGES && $time - edge_time > latest) latest = $time - edge_time;

  initial begin #(PERIOD/2); forever begin clk = 1; #(PERIOD/2) clk = 0; #(PERIOD - PERIOD/2); end end

  initial begin
    fs = $fopen("stim.txt", "r");
    for (n = 0; n < `STIMS; n = n + 1) begin
      code = $fscanf(fs, "%d %b\n", t, v);
      // girişler başka bir periyotta da clock kenarına olan mesafelerini korur
      if (t > 5000) begin at = ((t - 5000) / 10000) * PERIOD + PERIOD/2 + ((t - 5000) % 10000);  #(at - $time); end
      {rst, emergency, alarm_ack, a, b} = v;
    end
  end

  initial begin
    $readmemb("expect.txt", want);
    #(PERIOD/2 - 1);
    for (i = 0; i < `EDGES; i = i + 1) begin
      if (i >= 25) begin                // modellerin global reset'inden sonra
        compared = compared + 1;
        if (got !== want[i]) begin
          wrong = wrong + 1;
          if (af !== want[i][`OW-8 -: `IW]) wrong_floor = wrong_floor + 1;
          if (wrong <= 5) $display("DIFFERENT edge %0d t=%0t assigned_floor=%b must be %b", i, $time, af, want[i][`OW-8 -: `IW]);
        end
      end
      #(PERIOD);
    end
    $display("REPLAY latest_output_change=%0d", latest);
    $display("REPLAY compared_edges=%0d different=%0d of these assigned_floor=%0d", compared, wrong, wrong_floor);
    $display("REPLAY_DONE");  $finish;
  end
endmodule
