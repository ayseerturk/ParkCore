`timescale 1 ps / 1 ps
`include "size.vh"
// parkcore_system'in yalnızca Verilog ile timing simülasyonu. Her çıkış biti her yükselen kenardan 1 ps önce
// RTL ile (tb_system_record.vhd) karşılaştırılır. Ayrıca her çıkış biti bir clock periyodunda en fazla bir kez
// değişebilir: ikinci bir değişiklik geçici darbedir (transient). scripts/system_replay.py kullanır.
module tb_system_replay;
  parameter PERIOD = 10000;
  localparam Z = `FLOORS + 2, CW = 7+`IW+2*`TW+`FLOORS*`FW+15, W = CW + 4+2*`TW+7+4+2*`FLOORS*`FW+12*`FLOORS+`IW+1;
  reg clk = 0;  reg rst, emergency, alarm_ack;  reg [Z-1:0] a, b;
  wire [W-1:0] got;  reg [W-1:0] want [0:`EDGES-1];  reg [W-1:0] old;
  reg [2*Z+2:0] v;
  integer fs, n, i, k, code, compared = 0, wrong = 0, transients = 0, barrier_transients = 0, opened = 0, entry_hold = 0, latest = 0;
  integer seen [0:W-1];  time t, at, edge_time = 0;

  parkcore_system dut (.clk(clk), .rst(rst), .entry_sensor_a(a[0]), .entry_sensor_b(b[0]),
    .exit_sensor_a(a[1]), .exit_sensor_b(b[1]), .floor_sensor_a(a[Z-1:2]), .floor_sensor_b(b[Z-1:2]),
    .emergency(emergency), .alarm_ack(alarm_ack),
    .entry_barrier_open(got[W-1]), .exit_barrier_open(got[W-2]), .entry_denied(got[W-3]), .assigned_valid(got[W-4]),
    .garage_full(got[W-5]), .count_valid(got[W-6]), .alarm(got[W-7]), .assigned_floor(got[W-8 -: `IW]),
    .total_count(got[W-8-`IW -: `TW]), .transit_count(got[W-8-`IW-`TW -: `TW]),
    .floor_counts(got[W-8-`IW-2*`TW -: `FLOORS*`FW]), .occupancy_percent(got[W-CW+14 -: 7]),
    .occupancy_level(got[W-CW+7 -: 2]), .fault_flags(got[W-CW+5 -: 6]),
    .sign_green(got[W-CW-1]), .sign_red(got[W-CW-2]), .sign_fault(got[W-CW-3]), .data_valid(got[W-CW-4]),
    .disp_total(got[W-CW-5 -: `TW]), .disp_transit(got[W-CW-5-`TW -: `TW]), .disp_percent(got[W-CW-5-2*`TW -: 7]),
    .disp_lamps(got[W-CW-12-2*`TW -: 4]), .floor_occupied(got[12*`FLOORS+`IW+2*`FLOORS*`FW -: `FLOORS*`FW]),
    .floor_free(got[12*`FLOORS+`IW+`FLOORS*`FW -: `FLOORS*`FW]), .floor_percent(got[12*`FLOORS+`IW -: 7*`FLOORS]),
    .floor_lamps(got[5*`FLOORS+`IW -: 4*`FLOORS]), .floor_full(got[`FLOORS+`IW -: `FLOORS]),
    .recommend_floor(got[`IW -: `IW]), .recommend_valid(got[0]));

  initial begin old = 0; for (k = 0; k < W; k = k + 1) seen[k] = 0; end
  always @(posedge clk) begin edge_time = $time; for (k = 0; k < W; k = k + 1) seen[k] = 0; end
  always @(got) begin
    if (i > 25 && i < `EDGES) begin
      if ($time - edge_time > latest) latest = $time - edge_time;
      for (k = 0; k < W; k = k + 1) if (got[k] !== old[k]) begin
        seen[k] = seen[k] + 1;
        if (seen[k] > 1) begin transients = transients + 1; if (k >= W-2) barrier_transients = barrier_transients + 1; end
      end
      if (got[W-1] && !old[W-1]) opened = opened + 1;
    end
    old = got;
  end

  initial begin #(PERIOD/2); forever begin clk = 1; #(PERIOD/2) clk = 0; #(PERIOD - PERIOD/2); end end
  initial begin
    fs = $fopen("stim.txt", "r");
    for (n = 0; n < `STIMS; n = n + 1) begin
      code = $fscanf(fs, "%d %b\n", t, v);
      if (t > 5000) begin at = ((t - 5000) / 10000) * PERIOD + PERIOD/2 + ((t - 5000) % 10000);  #(at - $time); end
      {rst, emergency, alarm_ack, a, b} = v;
    end
  end
  initial begin
    $readmemb("expect.txt", want);
    #(PERIOD/2 - 1);
    for (i = 0; i < `EDGES; i = i + 1) begin
      if (i >= 30) begin
        compared = compared + 1;
        if (got !== want[i]) begin wrong = wrong + 1; if (wrong <= 3) $display("DIFFERENT edge %0d bits %b", i, got ^ want[i]); end
      end
      #(PERIOD);
    end
    $display("REPLAY latest_output_change=%0d", latest);
    $display("REPLAY transients=%0d barrier_transients=%0d entry_arm_openings=%0d", transients, barrier_transients, opened);
    $display("REPLAY compared_edges=%0d different=%0d", compared, wrong);
    $display("REPLAY_DONE");  $finish;
  end
endmodule
