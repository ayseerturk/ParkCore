# vivado/parkcore.xpr'ın bitmiş her tasarım run'ı için, -tclargs'tan sonra verilen klasöre (varsayılan
# build/vivado_reports) bir metin raporu yazar. Tasarım değişmez. Önceki raporlar yerinde kalır:
# docs/verification/evidence/final/vivado_reports PK-008I öncesindeki çekirdek parkcore_top'u içerir.
#
#   vivado.bat -mode batch -nojournal -log build/reports.log -source scripts/report_vivado_runs.tcl \
#     -tclargs docs/verification/evidence/pk008i/vivado_reports

set root [file normalize [file join [file dirname [info script]] ..]]
set out  [file normalize [expr {$argc > 0 ? [lindex $argv 0] : "$root/build/vivado_reports"}]]
file mkdir $out

# Başlık ve kullanıcı satırları makine adını ve yerel yolları içerir; bu yüzden çıkarılır
proc add {file text} {
  set f [open $file a]
  fconfigure $f -translation lf
  foreach line [split $text \n] {
    if {![regexp {^\| (Host|Command|Date|Tool Version)\s*:} $line]} { puts $f [string trimright $line] }
  }
  close $f
}
proc count {filter} { return [llength [get_cells -hierarchical -quiet -filter $filter]] }

foreach {run size} {1 3x10 5x16 5x16 16x255 16x255
                    res 3x10_res res_5x16 5x16_res res_16x255 16x255_res} {
  open_checkpoint [lindex [glob $root/vivado/parkcore.runs/impl_$run/*_routed.dcp] 0]
  set file $out/$size.txt
  close [open $file w]
  set worst [get_timing_paths -max_paths 1 -setup]
  set hold  [get_timing_paths -max_paths 1 -hold]
  set ffs   [get_cells -hierarchical -filter {PRIMITIVE_SUBGROUP == flop}]
  add $file "ParkCore $size, top [get_property TOP [current_design]], xc7a35tcpg236-1, out of context, after routing
setup slack            [get_property SLACK $worst] ns
hold slack             [get_property SLACK $hold] ns
clocks                 [get_clocks] (period [get_property PERIOD [get_clocks]] ns)
clock nets of the FFs  [lsort -unique [get_nets -segments -top_net_of_hierarchical_group -of_objects [get_pins -of_objects $ffs -filter {IS_CLOCK}]]]
flip-flops             [llength $ffs]
  synchronous reset/set [count {REF_NAME == FDRE || REF_NAME == FDSE}]
  asynchronous reset/set [count {REF_NAME == FDCE || REF_NAME == FDPE}]
latches                [count {PRIMITIVE_SUBGROUP == latch}]
"
  foreach {title command} {
    UTILIZATION  {report_utilization -return_string}
    TIMING       {report_timing_summary -delay_type min_max -max_paths 3 -return_string}
    CHECK_TIMING {check_timing -verbose -return_string}
    DRC          {report_drc -return_string}
    METHODOLOGY  {report_methodology -return_string}
    CLOCKS       {report_clock_utilization -return_string}
    CONTROL_SETS {report_control_sets -return_string}
    CDC          {report_cdc -details -return_string}
  } {
    add $file "\n######## $title"
    add $file [{*}$command]
  }
  close_design
  puts "PARKCORE: $file"
}
