# ParkCore clock kısıtı: 100 MHz, G_CLK_HZ'nin varsayılan değeri.
# G_CLK_HZ değişirse bu periyot da onunla birlikte değişmelidir.
# Pin konumu yok: proje gereksinimleri bir kart belirtmez, bu yüzden uydurulmaz.
create_clock -name clk -period 10.000 [get_ports clk]

# Sensörler, emergency ve alarm_ack asenkrondur ve iki aşamalı synchronizer'lara
# (input_conditioner) girer. Varış zamanlarının bir anlamı yoktur.
set_false_path -from [get_ports {entry_sensor_* exit_sensor_* floor_sensor_* emergency alarm_ack}]

# Çıkışlar için tanımlanacak bir kart timing'i yoktur; bu yüzden yolları kısıtsız bırakılır
# ve check_timing raporunda öyle görünür. rst'nin giriş timing'i out-of-context clock modeline
# bağlıdır ve parkcore_ooc.xdc içindedir (PK-008M).
