# Yalnızca out-of-context implementasyon için: tasarımın içinde clock buffer yoktur.
# Bu satır timing analizine, clk global bir clock buffer'dan geliyormuş gibi gerçek clock
# gecikmelerini hesaplatır. Bir pin ataması değildir.
set_property HD.CLK_SRC BUFGCTRL_X0Y16 [get_ports clk]

# rst giriş timing'i (PK-008M). rst senkron bir reset'tir: kart sarmalayıcısındaki reset synchronizer'ının
# aynı clk ile çalışan flip-flop'undan gelir. Arayüz varsayımı (ölçülmüş bir kart değeri değildir;
# simülasyon testbench'leriyle aynı): rst, clock kenarı register'lara ulaştıktan sonra değişir ve en geç
# 3.0 ns sonra geçerlidir. Vivado input delay'i port'taki clock kenarına göre ölçer; register'lardaki
# kenar bu out-of-context modelde Vivado'nun tahminine göre en geç 1.808 ns sonra gelir (PK-008L
# checkpoint'lerinde ölçüldü, 1.9 ns'ye yuvarlandı). Bu yüzden iki sınır da 1.9 ns kaydırılır:
#   min = 1.9 + 0.0 = 1.9 ns (hold: rst, register'lardaki kenardan önce değişmez)
#   max = 1.9 + 3.0 = 4.9 ns (setup: register'lara 7.0 ns'den az bir yol kalır)
# Ayrıntı: docs/verification/evidence/pk008m/RESET_TIMING.md
set_input_delay -clock clk -max 4.900 [get_ports rst]
set_input_delay -clock clk -min 1.900 [get_ports rst]
