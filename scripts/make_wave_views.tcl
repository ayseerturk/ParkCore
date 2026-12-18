# Sistem testinin XSim dalga görünümlerini tb/waves/system_<view>.wcfg olarak yazar; "reservation"
# argümanıyla isteğe bağlı modun tb/waves/reservation_burst.wcfg görünümünü yazar.
# Yalnızca bir görünümü değiştirmek için gerekir; bitmiş dosyalar depodadır.
#
#   vivado.bat -mode batch -nojournal -log build/wave_views.log -source scripts/make_wave_views.tcl \
#     [-tclargs reservation]
#
# Her sinyal simüle edilen tasarıma karşı denetlenir; böylece adı değişmiş bir sinyal betiği durdurur.
# Bir görünüm, senaryosunun zaman aralığını da saklar (docs/verification/VIVADO_WAVEFORMS.md).

catch {unset ::env(NoDefaultCurrentDirectoryInExePath)}
set root [file normalize [file join [file dirname [info script]] ..]]
set reservation [expr {[lindex $argv 0] eq "reservation"}]
set simset [expr {$reservation ? "sim_system_res" : "sim_system"}]
set prefix [expr {$reservation ? "reservation" : "system"}]
open_project $root/vivado/parkcore.xpr
current_fileset -simset [get_filesets $simset]
# Vivado bazen kendi dosyalarından birini okuyamaz; bu yüzden başlatma tekrarlanır
for {set try 1} {$try <= 3} {incr try} {
  if {![catch {launch_simulation -simset $simset} message]} { break }
  puts "PARKCORE_NOTE: attempt $try: [lindex [split $message \n] 0]"
}
if {$try > 3} { return -code error "simulation did not start" }

set tb  /tb_parkcore_top
set dut $tb/dut

# token: {etiket, nesne, sayı tabanı}; "-" varsayılan sayı tabanını korur
array set signal [list \
  clk        [list clk $tb/clk -]                   rst       [list rst $tb/rst -] \
  entry_a    [list {entry A} "$tb/raw_a\[0\]" -]    entry_b   [list {entry B} "$tb/raw_b\[0\]" -] \
  exit_a     [list {exit A} "$tb/raw_a\[1\]" -]     exit_b    [list {exit B} "$tb/raw_b\[1\]" -] \
  entry_pass [list {entry passage state} "$dut/\\g_zone(0)\\/passage/state" -] \
  exit_pass  [list {exit passage state}  "$dut/\\g_zone(1)\\/passage/state" -] \
  entry_gate [list {entry gate state} $dut/entry_gate/state -] \
  exit_gate  [list {exit gate state}  $dut/exit_gate/state -] \
  entry_timer [list {entry gate timer} $dut/entry_gate/timer_ticks -] \
  exit_timer  [list {exit gate timer}  $dut/exit_gate/timer_ticks -] \
  unassigned [list unassigned $dut/entry_gate/unassigned -] \
  entry_open [list entry_barrier_open $tb/entry_open -]  exit_open [list exit_barrier_open $tb/exit_open -] \
  denied     [list entry_denied $tb/denied -] \
  assigned   [list {assigned_floor (0 = floor 1)} $tb/assigned unsigned] \
  valid      [list assigned_valid $tb/assigned_valid -] \
  total      [list total_count $tb/total unsigned]  transit  [list transit_count $tb/transit unsigned] \
  percent    [list occupancy_percent $tb/percent unsigned]  level [list occupancy_level $tb/level bin] \
  full       [list garage_full $tb/full -]          intact   [list count_valid $tb/count_valid -] \
  emergency  [list emergency $tb/emergency -]       ack      [list alarm_ack $tb/alarm_ack -] \
  alarm      [list alarm $tb/alarm -] \
  in_event   [list {entry complete (pass_ab)} "$dut/pass_ab\[0\]" -] \
  out_event  [list {exit complete (pass_ab)}  "$dut/pass_ab\[1\]" -] \
  in_back    [list {entry reversed (pass_ba)} "$dut/pass_ba\[0\]" -] \
  out_back   [list {exit reversed (pass_ba)}  "$dut/pass_ba\[1\]" -] \
  idle1      [list {floor 1 timeout timer} "$dut/\\g_zone(2)\\/passage/idle_ticks" -]]
foreach n {1 2 3} {
  set z [expr {$n + 1}]
  set signal(f${n}_a)    [list "floor $n A" "$tb/raw_a\[$z\]" -]
  set signal(f${n}_b)    [list "floor $n B" "$tb/raw_b\[$z\]" -]
  set signal(f${n}_pass) [list "floor $n passage state" "$dut/\\g_zone($z)\\/passage/state" -]
  set signal(f${n})      [list "floor $n count" "$dut/occupancy/floors\[[expr {$n - 1}]\]" -]
}
foreach {bit name} {0 SEQUENCE 1 TIMEOUT 2 COUNT_INTEGRITY 3 OVER_CAPACITY 4 WRONG_WAY 5 TRANSIT} {
  set signal($name) [list "flag $name" "$tb/flags\[$bit\]" -]
}

foreach n {1 2 3} {
  set signal(r${n}) [list "reservations for floor $n" "$dut/allocator/g_reservation/reserved\[[expr {$n - 1}]\]" -]
}

set flags {=Faults SEQUENCE TIMEOUT COUNT_INTEGRITY OVER_CAPACITY WRONG_WAY TRANSIT alarm}
# görünüm, ms cinsinden başlangıç ve bitiş, sinyaller; "=Metin" bir bölüm başlatır
set views [list \
  lifecycle 100 610 {{=Clock and reset} clk rst =Sensors entry_a entry_b f1_a f1_b exit_a exit_b
    =Entry entry_pass entry_gate entry_open assigned valid =Exit exit_pass exit_gate exit_open
    =Counters total transit f1 percent} \
  assignment 651 1210 {=Sensors entry_a entry_b f1_a f1_b f2_a f2_b f3_a f3_b
    =Recommendation entry_open assigned valid =Counters total transit f1 f2 f3} \
  levels 2900 5800 {=Entry entry_open =Counters total transit f1 f2 f3 =Occupancy percent level full} \
  full_denial 5780 6880 {=Sensors entry_a entry_b exit_a exit_b f3_a f3_b
    =Entry entry_gate unassigned entry_open denied assigned valid =Exit exit_gate exit_open
    =Counters total transit full} \
  entry_exit 7440 7560 {{=Clock and reset} clk rst =Sensors entry_a entry_b exit_a exit_b
    {=Direction and completion} entry_pass exit_pass in_event out_event =Counters total transit} \
  floors 7800 8155 {=Sensors entry_a entry_b exit_a exit_b f1_a f1_b f2_a f2_b f3_a f3_b
    =Counters total transit f1 f2 f3 intact} \
  incomplete_passages 8171 8870 {=Sensors entry_a entry_b {=Direction and completion} entry_pass in_event in_back
    =Entry entry_gate entry_open {=Counters (change only at the end)} total transit alarm} \
  wrong_way 26040 26500 {=Sensors entry_a entry_b exit_a exit_b {=Direction and completion}
    entry_pass exit_pass in_event in_back out_event out_back =Barriers entry_open exit_open
    =Counters total {=Faults} WRONG_WAY alarm ack} \
  reopening 45585 45705 {=Exit exit_a exit_b exit_pass exit_gate exit_timer exit_open
    =Entry entry_a entry_b entry_gate entry_timer entry_open} \
  emergency 24890 25390 {=Inputs emergency entry_a entry_b exit_a exit_b =Barriers entry_gate exit_gate
    entry_open exit_open denied =Counters total full =Faults OVER_CAPACITY alarm} \
  timeout 11050 11640 {{=Floor 1 sensors} f1_a f1_b f1_pass idle1 =Counters total transit f1
    =Faults TIMEOUT SEQUENCE alarm =Barriers entry_open exit_open} \
  reset_resync 26590 26800 {{=Clock and reset} clk rst =Sensors entry_a entry_b {=Recovery} entry_pass exit_pass
    entry_gate exit_gate entry_open exit_open =Counters total assigned valid =Faults SEQUENCE alarm} \
  faults 19738 19770 [concat {{=Clock and reset} clk rst =Sensors entry_a entry_b exit_a exit_b f1_a f1_b
    {=Passage states} entry_pass exit_pass f1_pass =Counters total intact} $flags] \
  missed_vehicle 30030 30330 [concat {{=Clock and reset} rst =Sensors entry_a entry_b f1_a f1_b
    {=Passage states} entry_pass f1_pass entry_open =Counters total transit f1 intact} $flags]]

if {$reservation} {
  set views [list \
    burst 7560 8155 {=Sensors entry_a entry_b exit_a exit_b f1_a f1_b f2_a f2_b f3_a f3_b
      =Recommendation entry_open assigned {=Vehicles on the way} r1 r2 r3 {=Counters (physical)} total transit f1 f2 f3 intact}]
}

foreach {view start stop tokens} $views {
  create_wave_config $view
  foreach token $tokens {
    if {[string index $token 0] eq "="} {
      add_wave_divider [string range $token 1 end]
      continue
    }
    lassign $signal($token) label object radix
    set options [list -name $label]
    if {$radix ne "-"} { lappend options -radix $radix }
    add_wave {*}$options [list $object]
  }
  set file $root/tb/waves/${prefix}_$view.wcfg
  save_wave_config $file
  # Aralığı, imleci ve sütun genişliklerini yalnızca GUI saklar; bu yüzden burada eklenir.
  # Vivado 2022.2 ölçeği, pencere gerçek boyutuna ulaşmadan önce 119 piksellik bir dalga alanı
  # için hesaplar. Bu yüzden saklanan bitiş, varsayılan yerleşimde 1920 piksel genişliğindeki
  # bir pencerenin dalga alanı olan yaklaşık 750 piksele göre düzeltilir.
  set shown [format %.6f [expr {$start + ($stop - $start) * 119.0 / 750.0}]]
  set zoom "   <zoom_setting>\n      <ZoomStartTime time=\"$start.000000 ms\"></ZoomStartTime>\n"
  append zoom "      <ZoomEndTime time=\"$shown ms\"></ZoomEndTime>\n"
  append zoom "      <Cursor1Time time=\"$start.000000 ms\"></Cursor1Time>\n   </zoom_setting>"
  set columns "   <column_width_setting>\n      <NameColumnWidth column_width=\"230\"></NameColumnWidth>\n"
  append columns "      <ValueColumnWidth column_width=\"110\"></ValueColumnWidth>\n   </column_width_setting>"
  set f [open $file]; set text [read $f]; close $f
  regsub {   <column_width_setting>\s*</column_width_setting>} $text $columns text
  regsub {   <zoom_setting>\s*</zoom_setting>} $text $zoom text
  set f [open $file w]; fconfigure $f -translation lf; puts -nonewline $f $text; close $f
  puts "PARKCORE: $file"
}
puts "PARKCORE_DONE: wave views"
