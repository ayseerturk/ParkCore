# Takip edilen kaynaklardan Vivado 2022.2 projelerini oluşturur: vivado/parkcore.xpr (tasarımın üst seviyesi
# parkcore_system) ve vivado/core_gate/core_gate.xpr (çekirdek parkcore_top'un gate-level simülasyonu).
#
#   vivado.bat -mode batch -nojournal -nolog -source scripts/create_vivado_project.tcl
#   ya da Vivado GUI'de: Tools > Run Tcl Script...
#
# Proje src/, tb/ ve constraints/ içindeki dosyalara başvurur; hiçbir şey kopyalanmaz.
# Var olan bir projenin üzerine hiçbir zaman yazılmaz: önce Vivado'yu kapatın ve vivado/ klasörünü silin.
#
# Bir Vivado projesinin bütün run'ları için tek bir üst seviyesi vardır; bu yüzden çekirdeğin gate-level run'ları ikinci bir projededir.
#
# vivado/parkcore.xpr, üst seviye parkcore_system. Tasarım run'ları (hepsi xc7a35tcpg236-1, out of context, 100 MHz):
#   synth_1      impl_1       3 x 10, gerçek süreler
#   synth_5x16   impl_5x16    5 x 16
#   synth_16x255 impl_16x255  16 x 255
#   synth_res*   impl_res*    aynı üç boyut, G_RESERVATION_EN = true ile (isteğe bağlı mod)
# Simülasyon setleri: sim_system aktiftir; diğer her testbench için bir set daha vardır.
# vivado/core_gate/core_gate.xpr, üst seviye parkcore_top:
#   synth_gate*  impl_gate*   kısa süreler, yalnızca gate-level simülasyon için; gate_res* isteğe bağlı mod
#   sim_gate*                 bu run'ların netlist'leri üzerinde tb_gate_level (synth_1/impl_1: çekirdek, 3 x 10, gerçek süreler)

set root [file normalize [file join [file dirname [info script]] ..]]
set dir  $root/vivado
set part xc7a35tcpg236-1         ;# temsilî cihaz; gereksinimler bir kart belirtmez

foreach xpr [list $dir/parkcore.xpr $dir/core_gate/core_gate.xpr] {
  if {[file exists $xpr]} {
    puts "PARKCORE_ERROR: $xpr exists. Delete the folder vivado/ to create it again."
    return -code error "project exists"
  }
}
if {[llength [get_parts -quiet $part]] == 0} { return -code error "part $part is not installed" }

# Proje ayarları, tasarım kaynakları ve kısıtlar; iki projede de aynı
proc new_project {name folder top} {
  global root part
  create_project $name $folder -part $part
  set_property target_language    VHDL  [current_project]
  set_property simulator_language Mixed [current_project]
  set_property xsim.array_display_limit 1024 [current_project]

  # Yapısal sorunlar log'da gizli kalmak yerine run'ı durdurur
  set_msg_config -id {Synth 8-327}  -new_severity ERROR   ;# çıkarılmış latch
  set_msg_config -id {Synth 8-6859} -new_severity ERROR   ;# birden fazla sürücü
  set_msg_config -id {Synth 8-3352} -new_severity ERROR   ;# birden fazla sürücü

  add_files -norecurse [lsort [glob $root/src/*.vhd]]
  set_property file_type {VHDL 2008} [get_files -of_objects [get_filesets sources_1] *.vhd]
  set_property top $top [get_filesets sources_1]

  add_files -fileset constrs_1 -norecurse \
    [list $root/constraints/parkcore_top.xdc $root/constraints/parkcore_ooc.xdc]
  set_property used_in {implementation} [get_files parkcore_ooc.xdc]
}

# ---------------------------------------------------------------- tasarım kaynakları
new_project parkcore $dir parkcore_system

# ---------------------------------------------------------------- simülasyon setleri
# netlist_adapter.vhd ve system_adapter.vhd dahil edilmez: her biri ikinci bir parkcore_top entity'si içerir.
# Başka bir garaj boyutunu test etmek için bir seti aktif yapın ve generic'lerini değiştirin:
# Settings > Simulation > Generics, örneğin G_FLOORS=4 G_CAPACITY=20.
proc add_simulation {name top {generics {}}} {
  global root
  if {[llength [get_filesets -quiet $name]] == 0} { create_fileset -simset $name }
  set set [get_filesets $name]
  add_files -fileset $set -norecurse [list $root/tb/tb_support_pkg.vhd $root/tb/$top.vhd]
  set_property file_type {VHDL 2008} [get_files -of_objects $set *.vhd]
  set_property top $top $set
  set_property top_lib xil_defaultlib $set
  set_property -name {xsim.simulate.runtime} -value {all} -objects $set
  # Her sinyal kaydedilir; böylece run'dan sonra bir dalga görünümü açılabilir
  set_property -name {xsim.simulate.log_all_signals} -value {true} -objects $set
  if {$generics ne ""} { set_property generic $generics $set }
}
add_simulation sim_system     tb_parkcore_top
add_simulation sim_parkcore_system     tb_parkcore_system {G_STEPS=1000}
add_simulation sim_parkcore_system_res tb_parkcore_system {G_RESERVATION=true G_STEPS=1000}
add_simulation sim_assignment tb_assignment
add_simulation sim_findings   tb_findings {G_STEPS=2000}
add_simulation sim_system_5x16   tb_parkcore_top {G_FLOORS=5 G_CAPACITY=16}
add_simulation sim_system_res    tb_parkcore_top {G_RESERVATION=true G_RANDOM_STEPS=2000}
add_simulation sim_reservation   tb_floor_reservation {G_STEPS=2000}
add_simulation sim_capacity      tb_capacity
add_simulation sim_capacity_res  tb_capacity {G_RESERVATION=true}
add_simulation sim_traffic_res   tb_traffic {G_RESERVATION=true G_STEPS=5000}
add_simulation sim_system_16x255 tb_parkcore_top {G_FLOORS=16 G_CAPACITY=255 G_DIRECTED=false G_RANDOM_STEPS=2000}
foreach unit {passage_fsm entry_gate_fsm exit_gate_fsm occupancy_manager occupancy_status
              floor_allocator fault_manager input_conditioner tick_generator passage_chain parkcore_pkg} {
  add_simulation sim_$unit tb_$unit
}
# Sistem testinin dalga görünümleri; Vivado run'dan sonra her görünüm için bir sekme açar.
add_files -fileset sim_system -norecurse [lsort [glob $root/tb/waves/system_*.wcfg]]
add_files -fileset sim_system_res -norecurse [glob -nocomplain $root/tb/waves/reservation_*.wcfg]

current_fileset -simset [get_filesets sim_system]
delete_fileset [get_filesets sim_1]

# ---------------------------------------------------------------- tasarım run'ları
set short_times "-generic G_CLK_HZ=1000 -generic G_FILTER_MS=3 -generic G_HOLD_OPEN_MS=30\
                 -generic G_CLOSE_TRAVEL_MS=20 -generic G_PASSAGE_TIMEOUT_MS=400"
proc add_run {suffix generics} {
  global part
  if {$suffix ne "1"} {
    create_run synth_$suffix -flow {Vivado Synthesis 2022} -constrset constrs_1 -part $part
    create_run impl_$suffix  -flow {Vivado Implementation 2022} -constrset constrs_1 \
      -parent_run synth_$suffix -part $part
  }
  set_property -name {STEPS.SYNTH_DESIGN.ARGS.MORE OPTIONS} \
    -value [string trim "-mode out_of_context $generics"] -objects [get_runs synth_$suffix]
  # scripts/vivado_build.tcl ile aynı adımlar
  set_property STEPS.PHYS_OPT_DESIGN.IS_ENABLED true [get_runs impl_$suffix]
}
add_run 1      {}
add_run 5x16   "-generic G_FLOORS=5 -generic G_FLOOR_CAPACITY=16"
add_run 16x255 "-generic G_FLOORS=16 -generic G_FLOOR_CAPACITY=255"
set on "-generic G_RESERVATION_EN=true"
add_run res        $on
add_run res_5x16   "-generic G_FLOORS=5 -generic G_FLOOR_CAPACITY=16 $on"
add_run res_16x255 "-generic G_FLOORS=16 -generic G_FLOOR_CAPACITY=255 $on"
set_property DESCRIPTION {3 x 10, real times} [get_runs synth_1]
set_property DESCRIPTION {5 x 16}             [get_runs synth_5x16]
set_property DESCRIPTION {16 x 255}           [get_runs synth_16x255]
foreach {suffix size} {{} {3 x 10} _5x16 {5 x 16} _16x255 {16 x 255}} {
  set_property DESCRIPTION "$size, reservations" [get_runs synth_res$suffix]
}
current_run [get_runs synth_1]

proc summary {xpr} {
  update_compile_order -fileset sources_1
  puts "PARKCORE: [file tail $xpr], top [get_property top [get_filesets sources_1]], design compile order"
  foreach file [get_files -compile_order sources -used_in synthesis] { puts "  [file tail $file]" }
  puts "PARKCORE: simulation sets [get_filesets -filter {FILESET_TYPE == SimulationSrcs}]"
  puts "PARKCORE: runs [get_runs]"
}
summary $dir/parkcore.xpr
close_project

# ---------------------------------------------------------------- çekirdeğin gate-level projesi
new_project core_gate $dir/core_gate parkcore_top
add_run 1 {}
set_property DESCRIPTION {core, 3 x 10, real times} [get_runs synth_1]
# Yalnızca synth_gate* / impl_gate* için post-synthesis ve post-implementation simülasyonu
add_simulation sim_gate        tb_gate_level
add_simulation sim_gate_5x16   tb_gate_level {G_FLOORS=5 G_CAPACITY=16}
add_simulation sim_gate_16x255 tb_gate_level {G_FLOORS=16 G_CAPACITY=255 G_VEHICLES=400}
add_simulation sim_gate_res        tb_gate_level {G_RESERVATION=true}
add_simulation sim_gate_res_5x16   tb_gate_level {G_FLOORS=5 G_CAPACITY=16 G_RESERVATION=true}
add_simulation sim_gate_res_16x255 tb_gate_level {G_FLOORS=16 G_CAPACITY=255 G_VEHICLES=400 G_RESERVATION=true}
current_fileset -simset [get_filesets sim_gate]
delete_fileset [get_filesets sim_1]
add_run gate        $short_times
add_run gate_5x16   "-generic G_FLOORS=5 -generic G_FLOOR_CAPACITY=16 $short_times"
add_run gate_16x255 "-generic G_FLOORS=16 -generic G_FLOOR_CAPACITY=255 $short_times"
add_run gate_res        "$on $short_times"
add_run gate_res_5x16   "-generic G_FLOORS=5 -generic G_FLOOR_CAPACITY=16 $on $short_times"
add_run gate_res_16x255 "-generic G_FLOORS=16 -generic G_FLOOR_CAPACITY=255 $on $short_times"
foreach {suffix size} {gate {3 x 10} gate_5x16 {5 x 16} gate_16x255 {16 x 255}} {
  set_property DESCRIPTION "$size, short times, for gate-level simulation" [get_runs synth_$suffix]
}
foreach {suffix size} {{} {3 x 10} _5x16 {5 x 16} _16x255 {16 x 255}} {
  set_property DESCRIPTION "$size, reservations, short times, for gate-level simulation" \
    [get_runs synth_gate_res$suffix]
}
current_run [get_runs synth_gate]
summary $dir/core_gate/core_gate.xpr
close_project
puts "PARKCORE_DONE: $dir/parkcore.xpr $dir/core_gate/core_gate.xpr"
