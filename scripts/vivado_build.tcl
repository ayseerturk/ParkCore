# Üst seviye parkcore_system'in proje dosyası olmadan sentezi ve out-of-context implementasyonu.
#
#   mkdir build/vivado        (bir kez)
#   vivado.bat -mode batch -nojournal -log build/vivado/vivado.log -source scripts/vivado_build.tcl
#
# Deponun kök klasöründen çalıştırın. -tclargs'tan sonra isteğe bağlı argümanlar:
#   <part> <floors> <floor capacity> <run name>      (varsayılanlar aşağıda)
#
# Gereksinimler bir FPGA belirtmez. Part, tasarımı ölçmek için kullanılan TEMSİLÎ bir Artix-7
# cihazıdır; dersin donanımı değildir. Akış out of context'tir: I/O buffer yok,
# pin konumu yok, bitstream yok.

set part     xc7a35tcpg236-1
set floors   3
set capacity 10
set run      default_3x10
foreach {name index} {part 0 floors 1 capacity 2 run 3} {
  if {$index < $argc} { set $name [lindex $argv $index] }
}

if {[llength [get_parts -quiet $part]] == 0} {
  puts "PARKCORE_ERROR: part $part is not installed"
  exit 1
}

set out build/vivado/$run
file mkdir $out

# scripts/run_regression.ps1 ile aynı derleme sırası
read_vhdl -vhdl2008 {
  src/parkcore_pkg.vhd
  src/tick_generator.vhd
  src/input_conditioner.vhd
  src/passage_fsm.vhd
  src/occupancy_manager.vhd
  src/occupancy_status.vhd
  src/floor_allocator.vhd
  src/entry_gate_fsm.vhd
  src/exit_gate_fsm.vhd
  src/fault_manager.vhd
  src/parkcore_top.vhd
  src/entry_sign.vhd
  src/floor_guidance.vhd
  src/parkcore_system.vhd
}
read_xdc constraints/parkcore_top.xdc

puts "PARKCORE: Vivado [version -short], part $part, $floors floors x $capacity"

# Yapısal sorunlar log'da gizli kalmak yerine run'ı durdurur.
set_msg_config -id {Synth 8-327}  -new_severity ERROR   ;# çıkarılmış latch
set_msg_config -id {Synth 8-6859} -new_severity ERROR   ;# birden fazla sürücü
set_msg_config -id {Synth 8-3352} -new_severity ERROR   ;# birden fazla sürücü

synth_design -top parkcore_system -part $part -mode out_of_context \
  -generic G_FLOORS=$floors -generic G_FLOOR_CAPACITY=$capacity

# Out of context'te clock buffer yoktur. Bu ayar timing analizine, clock global bir
# buffer'dan geliyormuş gibi gerçek clock gecikmelerini hesaplamasını söyler.
set_property HD.CLK_SRC BUFGCTRL_X0Y16 [get_ports clk]

proc write_reports {stage} {
  global out
  report_utilization    -file $out/${stage}_utilization.rpt
  report_timing_summary -file $out/${stage}_timing.rpt -check_timing_verbose
  report_clocks         -file $out/${stage}_clocks.rpt
  report_drc            -file $out/${stage}_drc.rpt
  report_methodology    -file $out/${stage}_methodology.rpt
}

proc count {filter} { return [llength [get_cells -hierarchical -quiet -filter $filter]] }

proc write_summary {stage} {
  set setup [get_timing_paths -quiet -delay_type max -max_paths 1]
  set hold  [get_timing_paths -quiet -delay_type min -max_paths 1]
  set clock_pins [get_pins -quiet -of_objects [all_registers] -filter {IS_CLOCK}]
  set clock_nets [lsort -unique [get_nets -quiet -segments -top_net_of_hierarchical_group \
                                   -of_objects $clock_pins]]
  puts "PARKCORE_RESULT: $stage LUT=[count {REF_NAME =~ LUT*}]\
 FF=[count {REF_NAME =~ FD*}] LATCH=[count {REF_NAME =~ LD*}]\
 CARRY4=[count {REF_NAME == CARRY4}] SRL_LUTRAM=[count {REF_NAME =~ SRL* || REF_NAME =~ RAM*}]\
 DSP=[count {REF_NAME =~ DSP*}] BRAM=[count {REF_NAME =~ RAMB*}]"
  puts "PARKCORE_RESULT: $stage register clock nets: $clock_nets"
  puts "PARKCORE_RESULT: $stage WNS=[get_property SLACK $setup] WHS=[get_property SLACK $hold]\
 worst setup path: [get_property STARTPOINT_PIN $setup] -> [get_property ENDPOINT_PIN $setup]"
}

write_reports synth
write_summary synth
check_timing -file $out/synth_check_timing.rpt

opt_design
place_design
phys_opt_design
route_design

write_reports route
write_summary route
report_route_status -file $out/route_status.rpt

puts "PARKCORE_RESULT: critical warnings [get_msg_config -severity {CRITICAL WARNING} -count],\
 warnings [get_msg_config -severity {WARNING} -count], errors [get_msg_config -severity {ERROR} -count]"
set slack [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
puts "PARKCORE_RESULT: 100 MHz after routing: [expr {$slack >= 0 ? {MET} : {NOT MET}}]"
puts "PARKCORE_DONE: $run"
