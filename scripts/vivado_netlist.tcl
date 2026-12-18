# parkcore_top'u tb_parkcore_top'un kısa süreleriyle sentezler ve simülasyon için
# fonksiyonel bir netlist yazar. scripts/xsim_crosscheck.ps1 çağırır.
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
}
synth_design -top parkcore_top -part xc7a35tcpg236-1 -mode out_of_context \
  -generic G_CLK_HZ=1000 -generic G_FILTER_MS=3 -generic G_HOLD_OPEN_MS=30 \
  -generic G_CLOSE_TRAVEL_MS=20 -generic G_PASSAGE_TIMEOUT_MS=400
write_vhdl -mode funcsim -force -rename_top parkcore_net build/xsim/parkcore_net.vhd
