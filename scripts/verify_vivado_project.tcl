# vivado/parkcore.xpr ve vivado/core_gate/core_gate.xpr projelerini GUI düğmeleriyle aynı komutlardan geçirir:
# her simülasyon seti, her tasarım run'ının sentezi ve implementasyonu, çekirdeğin gate-level simülasyonu.
#
#   vivado.bat -mode batch -nojournal -log build/vivado_project.log \
#     -source scripts/verify_vivado_project.tcl [-tclargs sim|runs|gate]
#
# Argüman verilmezse üç bölümün hepsi çalışır. Sonuçlar: build/vivado_project_<part>.txt

set root [file normalize [file join [file dirname [info script]] ..]]
set part_wanted [expr {$argc > 0 ? [lindex $argv 0] : "all"}]
# Bazı kabuklar ve araçlar bu değişkeni tanımlar. Vivado o zaman kendi compile.bat'ını başlatamaz:
# "'compile.bat' is not recognized" ya da "Spawn failed: Broken pipe".
catch {unset ::env(NoDefaultCurrentDirectoryInExePath)}

set failures 0

# Vivado 2022.2 bir oturumdaki birkaç simülasyondan sonra çıktı kanalını kaybedebilir
# ("can not find channel named stdout"); bu yüzden sonuçlar bir dosyaya da yazılır.
file mkdir $root/build
set result_file $root/build/vivado_project_$part_wanted.txt
close [open $result_file w]
proc say {line} {
  global result_file
  set f [open $result_file a]
  puts $f $line
  close $f
  catch {puts $line}
}

# Bir simülasyon, log'unda tamamlanma işareti bir kez varsa ve hiç hata yoksa geçer.
proc judge {name log} {
  global failures
  set text ""
  if {[file exists $log]} { set f [open $log]; set text [read $f]; close $f }
  set markers [regexp -all {TEST_PASSED: } $text]
  set errors  [regexp -all -line {^(Error|Failure|ERROR|FATAL)|CHECK_FAILED} $text]
  set checks "?"
  regexp {CHECKS_EXECUTED: (\d+)} $text -> checks
  set ok [expr {$markers == 1 && $errors == 0}]
  if {!$ok} { incr failures }
  say "PARKCORE_RESULT: simulation $name [expr {$ok ? {PASS} : {FAIL}}] checks=$checks errors=$errors"
}

proc simulate {set mode type} {
  global root failures
  current_fileset -simset [get_filesets $set]    ;# Vivado XSim seçeneklerini aktif setten alır
  set options [list -simset $set -mode $mode]
  set folder $mode
  if {$mode eq "behavioral"} { set folder behav } else {
    lappend options -type $type
    set folder [string map {post-synthesis synth post-implementation impl} $mode]/[string map {functional func timing timing} $type]
  }
  # Vivado bazen kendi dosyalarından birini okuyamaz (docs/management/TOOLCHAIN_NOTES.md)
  for {set try 1} {$try <= 3} {incr try} {
    if {![catch {launch_simulation {*}$options} message]} { break }
    say "PARKCORE_NOTE: $set $mode attempt $try: [lindex [split $message \n] 0]"
  }
  catch {close_sim -quiet}
  set sim [get_property DIRECTORY [current_project]]/[current_project].sim
  judge "$set $mode $type" $sim/$set/$folder/xsim/simulate.log
}

proc build {runs} {
  global failures
  foreach run $runs {
    for {set try 1} {$try <= 3} {incr try} {
      if {[get_property PROGRESS [get_runs impl_$run]] eq "100%"
          && ![get_property NEEDS_REFRESH [get_runs impl_$run]]} { break }
      reset_run synth_$run
      launch_runs impl_$run -jobs 2
      wait_on_runs impl_$run
      say "PARKCORE_NOTE: run $run attempt $try: synthesis '[get_property STATUS [get_runs synth_$run]]',\
            implementation '[get_property STATUS [get_runs impl_$run]]'"
    }
    set impl [get_runs impl_$run]
    set wns [get_property STATS.WNS $impl]
    set whs [get_property STATS.WHS $impl]
    if {[get_property PROGRESS $impl] ne "100%" || $wns eq "" || $wns < 0 || $whs < 0} { incr failures }
    say "PARKCORE_RESULT: run [current_project]/$run top [get_property top [get_filesets sources_1]] WNS=$wns WHS=$whs progress=[get_property PROGRESS $impl]"
  }
}

open_project $root/vivado/parkcore.xpr
if {$part_wanted in {all sim}} {
  foreach set [get_filesets -filter {FILESET_TYPE == SimulationSrcs}] {
    if {![string match sim_gate* $set]} { simulate $set behavioral {} }
  }
}

if {$part_wanted in {all runs}} { build {1 5x16 16x255 res res_5x16 res_16x255} }
current_fileset -simset [get_filesets sim_system]
close_project

open_project $root/vivado/core_gate/core_gate.xpr
if {$part_wanted in {all runs gate}} {
  build {gate gate_5x16 gate_16x255 gate_res gate_res_5x16 gate_res_16x255}
}

if {$part_wanted in {all gate}} {
  foreach run {gate gate_5x16 gate_16x255 gate_res gate_res_5x16 gate_res_16x255} {
    current_run [get_runs synth_$run]
    current_run [get_runs impl_$run]
    foreach {mode type} {post-synthesis functional post-synthesis timing
                         post-implementation functional post-implementation timing} {
      simulate sim_$run $mode $type
    }
  }
  current_run [get_runs synth_gate]
  current_run [get_runs impl_gate]
}

current_fileset -simset [get_filesets sim_gate]
say "PARKCORE_RESULT: failures $failures"
close_project
exit [expr {$failures > 0}]
