# ParkCore

[English](README.md) | **Türkçe**

Çok katlı bir otopark için sentezlenebilir VHDL-2008 ile yazılmış, parametrik bir kontrolcü. Araç geçişlerini
sensör çiftleriyle algılar, giriş ve çıkış bariyerlerini yönetir, toplam ve kat bazında doluluğu tutar, kabul
edilen her araca bir kat atar ve sensör hatalarını bildirir. Tasarım, kendi kendini denetleyen GHDL
regresyonlarıyla doğrulanmış ve temsilî bir AMD Artix-7 cihazı için out-of-context olarak implement edilmiştir.

![Spiral rampalı, giriş ve çıkış bariyer şeritli ve girişte bir tabelası olan üç katlı bir otoparkın 3B render görüntüsü](docs/images/parkcore-hero.jpg)

*Kontrolcünün tasarlandığı otopark modelinin kavramsal Blender görselleştirmesi: bariyerli bir giriş ve bir
çıkış, ortak bir rampa ve üç kat. Bu bir çizimdir, fiziksel bir prototip değildir; tasarım FPGA donanımında
çalıştırılmamış ve test edilmemiştir.*

## Genel Bakış

Otoparkın bir girişi ve bir çıkışı vardır. Her birinde bir bariyer ve hareket yönünde art arda yerleştirilmiş
iki varlık sensörü, A ve B, bulunur. Katlar ortak bir rampayla bağlıdır; rampa ile her kat arasındaki sınırda
bariyersiz bir sensör çifti daha vardır. Kontrolcü yalnızca bu sensörlerden

- her geçişin yönünü belirler ve yalnızca tamamlanmış geçişleri sayar;
- toplam sayıyı, her katın sayısını, rampalardaki araç sayısını, doluluk yüzdesini ve dört doluluk seviyesini
  (%0–49, %50–79, %80–99, %100) tutar;
- otopark doluysa girişi reddeder ve kabul edilen her araca bir kat atar;
- altında araç algılanan bir bariyeri hiçbir zaman indirmez ve acil durumda iki bariyeri de açık tutar;
- tutarsız sensör dizilerini ve sayıları algılayıp hata bayraklarıyla bildirir.

Varsayılan yapılandırma **10'ar yerli 3 kat, 100 MHz clock**'tur. Boyut ve bütün zaman değerleri generic'tir;
sayaç genişlikleri bunlardan `src/parkcore_pkg.vhd` içinde türetilir.

| Generic | Varsayılan | Aralık | Anlamı |
|---|---|---|---|
| `G_FLOORS` | 3 | 1–16 | kat sayısı |
| `G_FLOOR_CAPACITY` | 10 | 1–255 | kat başına yer |
| `G_CLK_HZ` | 100 000 000 | 1 000–10⁹, 1 000'in katı | clock frekansı |
| `G_FILTER_MS` | 20 | 1–1 000 | sensör filtre süresi |
| `G_HOLD_OPEN_MS` | 2 000 | 1–60 000 | bariyer kapanmadan önce bölgenin boş kalması gereken süre |
| `G_CLOSE_TRAVEL_MS` | 3 000 | 1–60 000 | bariyer kolunun inme süresi |
| `G_PASSAGE_TIMEOUT_MS` | 30 000 | 1–600 000 | tamamlanmayan bir geçiş için süre sınırı |
| `G_RESERVATION_EN` | `false` | | isteğe bağlı, rezervasyonu dikkate alan kat ataması |

Bu aralıkların dışındaki generic değerleri elaborasyonu durdurur.

## Temel Özellikler

- **Yönü ayırt eden geçiş algılama.** Her sensör çifti (giriş, çıkış ve her kat sınırı) için bir `passage_fsm`,
  tam A→B ya da B→A dizisini tanır. Geri dönen bir araç sayılmaz.
- **Güvenlik öncelikli bariyer kontrolü.** Açık bir bariyer ancak bölgesi `G_HOLD_OPEN_MS` boyunca boş kaldıktan
  sonra indirilir ve inerken bir araç görünürse yeniden açılır.
- **Doluluk yönetimi.** Toplam, kat ve rampa (transit) sayıları tamamlanan geçişlerden her clock'ta birlikte
  güncellenir; bütünlükleri denetlenir.
- **Kat ataması.** Kabul anında boş yeri olan en az dolu kat atanır; eşitlikte alt kat seçilir. Sentez
  zamanında seçilebilen, rezervasyonu dikkate alan isteğe bağlı bir mod vardır.
- **Acil durum modu.** Doluluktan bağımsız olarak iki bariyer de açılır ve açık tutulur.
- **Hata bildirimi.** Altı kalıcı hata bayrağı ve bir alarm çıkışı; neden ortadan kalkınca onay girişiyle silinir.
- **Register'lı sistem çıkışları.** Üst seviye `parkcore_system` her çıkışı bir flip-flop'tan sürer; ayrıca bir
  giriş ışığı (yeşil/kırmızı) ve kat göstergeleri için pipeline'lı değerler ekler.
- **Parametrik ve sınırlarda doğrulanmış.** Aynı RTL, 1×1'den 16×255'e kadar regresyonla test edilmiştir.

## Sistem Mimarisi

Tasarımda tek bir clock, senkron aktif yüksek reset ve yalnızca yükselen kenar process'leri vardır.

```
parkcore_system                       üst seviye: register'lı çıkışlar, ışık ve gösterge değerleri
  parkcore_top                        doğrulanmış çekirdek
    tick_generator                    sistem clock'undan 1 ms tick
    input_conditioner (x2)            sensörler için 2 FF synchronizer ve filtre; emergency, alarm_ack için synchronizer
    passage_fsm (x G_FLOORS + 2)      bir sensör çiftinde yön ve tamamlanma
    entry_gate_fsm, exit_gate_fsm     bariyerler ve kabul
    occupancy_manager                 toplam, kat ve transit sayıları, bütünlük
    occupancy_status                  yüzde, seviye, otopark dolu
    floor_allocator                   en az dolu kat, isteğe bağlı rezervasyon
    fault_manager                     kalıcı hata bayrakları ve alarm
  output registers                    her çekirdek çıkışı için bir tane
  entry_sign                          yeşil/kırmızı giriş ışığı, kendi passage_fsm'i ile
  floor_guidance                      gösterge değerleri, üç pipeline aşaması
```

![parkcore_top çekirdeğinin altı gruptan oluşan blok diyagramı: girişler, kabul ve bariyerler, geçiş algılama, sayım ve doluluk, hata yönetimi ve çıkışlar; modüller arasındaki sinyallerle birlikte](docs/images/core-architecture-tr.png)

*Çekirdek `parkcore_top`. Bölge indisi z: 0 giriş, 1 çıkış, 2+n kat n+1'in sınırı. `parkcore_system`'in çıkış
register'ları, `entry_sign` ve `floor_guidance` gösterilmemiştir.*

### Geçiş algılama

Her bölgede iki sensör vardır, A ve B (1 = araç var). Anlamları bölgeye göre değişir: girişte A dışarıda, B
içeride; çıkışta A içeride, B dışarıda; kat sınırında A rampa tarafında, B kat tarafındadır. Tam bir A→B geçişi
filtrelenmiş `10 → 11 → 01 → 00` dizisidir ve bir clock'luk `pass_ab` darbesi üretir; ters dizi `pass_ba`
üretir. Araç herhangi bir noktada durabilir ya da geri gidebilir; o zaman sayılmaz. Tek bir araca ait
olamayacak bir değişiklik (örneğin `00 → 11`) dizi hatası verir ve FSM iki sensör de boşalana kadar `ST_RESYNC`
durumunda bekler. `G_PASSAGE_TIMEOUT_MS` boyunca ilerlemeyen bir bölge zaman aşımı hatası verir.

![passage_fsm'in sekiz durumlu durum diyagramı: ST_RESYNC, ST_CLEAR, A'dan B'ye üç durum ve B'den A'ya üç durum; geçişler filtrelenmiş sensör değerleriyle etiketli](docs/images/passage-fsm-tr.png)

*`passage_fsm`: 15 normal geçiş (P1–P15) ve 7 hata geçişi (F1–F7). 22 geçişin hepsi regresyonda kullanılır ve
RTL ile clock clock eşleşir; kapı FSM'leriyle birlikte 43 geçişin 43'ü kapsanır.*

### Bariyerler ve kabul

`entry_gate_fsm` (5 durum), A'da bekleyen bir araç varsa ve boş yer bulunuyorsa giriş bariyerini açar ve aynı
anda araca katını atar. Yer yoksa `entry_denied` verir ve bariyeri kapalı tutar. Bir bariyer, bölgesi dolu
olduğu sürece açık kalır ve ancak bölge `G_HOLD_OPEN_MS` boyunca boş kaldıktan sonra kapanmaya başlar;
`G_CLOSE_TRAVEL_MS` süresince algılanan bir araç onu yeniden açar. Bariyer bir araç için zaten açıkken otopark
dolarsa bariyer açık kalır ve ret kırmızı ışıkla gösterilir. `exit_gate_fsm` (4 durum) aynı kuralları kabul
olmadan uygular. İki FSM de reset'ten sonra `ST_HOLD_OPEN` durumunda başlar; böylece bir kol ancak bölgesi boş
görüldükten sonra iner. `entry_barrier_open` ve `exit_barrier_open` komutlardır; tasarımda kol konumu geri
bildirimi yoktur.

### Doluluk ve kat ataması

`occupancy_manager`, bir clock'taki bütün geçiş darbelerini tek adımda uygular: giriş toplamı artırır, çıkış
azaltır, kata varış ya da kattan ayrılış bir aracı rampa ile o kat arasında taşır. Transit sayısı, toplamdan
katların toplamının çıkarılmasıyla bulunur. Sayılar tutarsızlaşırsa `count_valid` 0'a düşer ve reset'e kadar
öyle kalır.

`floor_allocator` bütün katları paralel karşılaştırır.

- **Varsayılan (`G_RESERVATION_EN = false`).** En az park etmiş aracı olan ve en az bir boş yeri bulunan kat
  atanır; eşitlikte alt kat seçilir. Henüz rampada olan araçlar sayılmaz; bu yüzden birkaçı aynı kata
  yönlendirilebilir.
- **İsteğe bağlı (`G_RESERVATION_EN = true`).** Her atama, o kata bir araç varana kadar o katta bir rezervasyon
  olarak da sayılır; böylece art arda gelen araçlar katlara dağıtılır. Araçlar tanınmadığı için rezervasyon
  yalnızca bir öneridir: yalnızca önerilen katı değiştirir, hiçbir zaman bir sayıyı, kabulü ya da bariyeri
  değiştirmez.

### Acil durum ve hatalar

`emergency` aktifken iki bariyer de `ST_HOLD_OPEN` durumuna geçer ve otopark dolu olsa bile açık kalır;
geçişler sayılmaya devam eder ve giriş ışığı kırmızıdır. Giriş bırakılınca her bariyer normal bekleme kuralıyla
kapanır.

`fault_manager`, `fault_flags` içinde altı kalıcı bayrak tutar ve bunları `alarm` çıkışında birleştirir:

| Bit | Bayrak | Neden |
|---|---|---|
| 0 | `SEQUENCE` | bir bölgede geçersiz sensör değişikliği |
| 1 | `TIMEOUT` | bir geçiş `G_PASSAGE_TIMEOUT_MS` boyunca ilerlemedi |
| 2 | `COUNT_INTEGRITY` | tutarsız sayılar; yalnızca reset ile silinir |
| 3 | `OVER_CAPACITY` | bir kat ya da otopark kapasitesini aştı |
| 4 | `WRONG_WAY` | giriş ya da çıkışın yönüne ters tamamlanmış geçiş |
| 5 | `TRANSIT` | katlarda otopark toplamından fazla araç var |

Bir bayrak, nedeni ortadan kalkıp `alarm_ack` uygulanana kadar 1 kalır.

### Register'lı sistem çıkışları

`parkcore_system` bütün çekirdek çıkışlarını register'lar; böylece bariyer komutlarında glitch olmaz ve çıkış
yolları kısadır, bedeli bir clock gecikmedir. Çekirdeğe iki özellik ekler:

- `entry_sign`: yalnızca girişteki kabul edilmiş bir araç için yeşil; reset, acil durum, ret, otopark dolu,
  geçersiz sayılar, giriş hataları ya da çok yakından takip durumunda kırmızı. Işık yalnızca çekirdeği okur;
  bir bariyeri tutamaz ya da indiremez.
- `floor_guidance`: kat başına dolu ve boş yerler, yüzdeler, lambalar ve dolu bayrakları, otopark toplamları ve
  önerilen kat; üç pipeline aşamasında hesaplanır. Sayılar geçerli değilse `data_valid` bütün müsaitlik
  bilgisini gizler.

## Doğrulama ve İmplementasyon

Aşağıda üç kanıt düzeyi ayrı tutulmuştur. Hepsi benzetim ya da statik timing sonucudur; **FPGA kartı, pin
ataması, bitstream ya da donanım testi kullanılmamıştır.**

### Davranışsal benzetim (GHDL 6.0.0)

Kendi kendini denetleyen testbench'ler RTL'i, kısmen referans modellerle, beklenen davranışa karşı denetler ve
her uyumsuzlukta başarısız olur. Bir koşu ancak GHDL 0 ile çıkarsa, log tam bir `TEST_PASSED` işareti içerirse
ve hiçbir assertion hatası, exception ya da zaman aşımı yoksa geçer. Negatif testler, test düzeneğinin
başarısızlıkları gerçekten yakaladığını denetler.

| Denetim | Yapılandırmalar | Sonuç |
|---|---|---|
| Regresyon | birimler ve tam çekirdek, 1×1'den 16×255'e, iki atama modu | 91/91 pozitif koşu (68 249 176 denetim); 51/51 negatif test beklendiği gibi başarısız |
| `parkcore_system` üzerinde çekirdek testleri | çıkış register'larını hesaba katan bir adaptör üzerinden çekirdek testbench'leri | 34/34 koşu (7 337 094 denetim) |
| Generic sınır kampanyası | 1–16 kat, 1–255 yer, iki mod | 80/80 koşu (8 822 083 denetim) |
| Mutation denetimi | bilerek eklenmiş 39 RTL hatası | 39/39 yakalandı; değiştirilmemiş tasarım geçer |
| FSM kapsamı | `passage_fsm`, `entry_gate_fsm`, `exit_gate_fsm` | 43/43 geçiş kullanıldı; RTL spesifikasyonla clock clock eşit |

![Normal girişin GTKWave dalga biçimi: giriş sensörleri A ve B, st_clear'dan st_ab_start, st_ab_middle ve st_ab_end üzerinden st_clear'a dönen geçiş durumu, st_closed'dan st_open, st_hold_open ve st_closing'e giden giriş bariyeri durumları, atanan kat 0 ve 0'dan 1'e değişen toplam ve transit sayıları](docs/images/waveform-normal-entry.png)

*Normal giriş; `system_3x10` regresyon koşusunun değiştirilmemiş GTKWave görüntüsü (çekirdek `parkcore_top`,
3×10, test clock'u 1 kHz, yani 1 clock = 1 ms). Araç önce A'dan, sonra B'den geçer; bariyer araç gelince açılır,
bölge boşalınca bekler ve kapanır; 1. kat (`assigned_floor = 0`) atanır. `pass_ab` yalnızca bir clock (200,5
ms'de) 1 olduğu için yaklaşık 150 ms'lik bu pencerede zor görülür; `total_count` ve `transit_count` bir clock
sonra, marker'da (201,5 ms) 0'dan 1'e geçer.*

### Gate-level benzetim (Vivado 2022.2, XSim)

| Denetim | Kapsam | Sonuç |
|---|---|---|
| Vivado'da davranışsal benzetim setleri | aynı testbench'ler | 23/23 |
| Native gate-level benzetim | çekirdek, Xilinx hücreleri, post-synthesis ve post-implementation, fonksiyonel ve timing; 3×10, 5×16, 16×255, rezervasyonlu ve rezervasyonsuz | 24/24 |
| `parkcore_system` timing replay'i | route edilmiş ve sentezlenmiş netlist'ler, Xilinx hücreleri ve bağımsız hücre modelleri | 12/12 ve 12/12; çıkışlarda glitch yok |

### Out-of-context implementasyon (Vivado 2022.2)

Hedef `xc7a35tcpg236-1` (Artix-7), temsilî cihaz olarak seçildi; özgün gereksinimler bir cihaz belirtmez. Out
of context, 100 MHz clock kısıtı, I/O buffer ya da pin konumu yok. Üst seviye `parkcore_system`.

| Yapılandırma | Amaç | WNS (ns) | WHS (ns) | LUT | FF |
|---|---|---|---|---|---|
| 3×10 | **varsayılan** | +1,685 | +0,136 | 368 | 533 |
| 3×10, rezervasyon | isteğe bağlı mod | +1,774 | +0,108 | 426 | 574 |
| 5×16 | ölçeklenebilirlik | +1,426 | +0,064 | 572 | 761 |
| 5×16, rezervasyon | ölçeklenebilirlik | +1,639 | +0,106 | 730 | 836 |
| 16×255 | generic sınırı | +0,293 | +0,106 | 2 241 | 1 998 |
| 16×255, rezervasyon | generic sınırı | +0,005 | +0,052 | 2 900 | 2 323 |

Varsayılan yapılandırma cihazın LUT'larının yaklaşık %1,8'ini ve flip-flop'larının %1,3'ünü kullanır; DSP ve
blok RAM kullanmaz. Bütün yapılandırmalar 100 MHz'de setup ve hold koşullarını sağlar, ancak 16×255 payları
küçüktür ve yerleşime bağlıdır. Çoğu yapılandırmada kritik yol `rst` portundan başlar; bu girişin gecikmesi
(clock kenarından sonra en çok 4,9 ns, en az 1,9 ns) ölçülmüş bir kart değeri değil, bir arayüz varsayımıdır.
Çıkışlar kısıtsızdır.

## Başlarken

### Doğrulanmış araç zinciri

| Araç | Sürüm | Gerektiği iş | Durum |
|---|---|---|---|
| Windows 11, Windows PowerShell | 5.1 | regresyon betiği | doğrulandı |
| GHDL | 6.0.0, mcode backend, Windows derlemesi | bütün davranışsal benzetim | doğrulandı |
| Python | 3.11 | mutation, FSM denetimi ve replay betikleri | doğrulandı |
| matplotlib | 3.10 | yalnızca `fsm_artifacts.py`'nin FSM diyagramı çıktısı | doğrulandı |
| GTKWave | 3.3.100 | isteğe bağlı; `tb/waves/` görünümleri | doğrulandı |
| AMD Vivado ML Standard | 2022.2 | sentez, implementasyon, gate-level benzetim | doğrulandı (aşağıya bakın) |

Başka işletim sistemleri, GHDL sürümleri ya da backend'leri, PowerShell 7 ve başka Vivado sürümleri test
edilmedi. Python betikleri ve GHDL ilke olarak platformdan bağımsızdır, ancak Windows dışında hiçbir koşu
yapılmadı.

### GHDL'in bulunması

GHDL depoyla gelmez. Betikler onu şu sırayla arar: `-Ghdl` parametresi (yalnızca `run_regression.ps1`), `GHDL`
ortam değişkeni, depodaki `.tools/ghdl-6.0.0/bin/ghdl.exe`, ardından `PATH`. `ghwdump.exe` (`fsm_artifacts.py`
kullanır) `GHWDUMP`, aynı `.tools` klasörü, GHDL'in klasörü ya da `PATH` üzerinden bulunur. Parametre, ortam
değişkeni ve `PATH` ile arama test edildi; `.tools` yedeği test edilmedi.

### Davranışsal regresyon

Depo kökünden, PowerShell'de:

```powershell
$env:GHDL = 'C:\path\to\ghdl\bin\ghdl.exe'   # ya da -Ghdl verin ya da ghdl'i PATH'e ekleyin

# Negatif testler dahil bütün birim ve çekirdek testleri (doğrulama makinesinde yaklaşık 6 dakika)
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/run_regression.ps1

# Yalnızca adında "passage" geçen testler
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/run_regression.ps1 -Filter passage

# parkcore_system üzerinde çekirdek testleri; 16x255 durumları daha uzun sınır ister
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/run_regression.ps1 -System -WallClockSeconds 900

# Generic sınırlarında 80 koşu
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/run_regression.ps1 -Boundary

# Bilerek eklenen RTL hatalarının hepsi yakalanmalı
python scripts/mutation_check.py

# Son regresyon koşusunun dalga biçimlerine karşı FSM denetimi (önce regresyonu çalıştırın)
python scripts/fsm_artifacts.py --check
```

Her koşu `REGRESSION PASSED` ya da `REGRESSION FAILED` ile biter; log'ları, dalga biçimlerini ve `summary.txt`
dosyasını `build/regression/`, `build/system/` ya da `build/boundary/` altına yazar. Varsayılan duvar saati
sınırı test koşusu başına 120 sn'dir. **En büyük iki sistem durumu, `system_16x255` ve `system_16x255_res`,
`-System` modunda bu sınırı aşar ve `-WallClockSeconds 900` gerektirir**; varsayılan sınırla tasarım yüzünden
değil, zaman aşımı yüzünden başarısız raporlanırlar. Mutation sonucu `build/mutation/result.txt` dosyasına
yazılır.

### Sentez ve implementasyon (isteğe bağlı)

Yukarıdaki Vivado sonuçları, özgün geliştirme ortamında, bunlardan yalnızca kaynak yorumlarında ayrılan RTL ve kısıt dosyalarıyla
bu betiklerle üretildi; Vivado akışları bu depodan yeniden çalıştırılmadı. Betikleri depo kökünden, Vivado 2022.2 `PATH`
üzerindeyken çalıştırın; `-log` kullanın ve `vivado.bat` çıktısını yönlendirmeyin:

```powershell
# parkcore_system, varsayılan 3x10, projesiz (sonuçlar build/vivado/default_3x10/ altında)
mkdir build/vivado
vivado -mode batch -nojournal -log build/vivado/vivado.log -source scripts/vivado_build.tcl

# Bütün yapılandırmaları ve benzetim setlerini içeren Vivado projeleri (vivado/ varsa önce silin)
vivado -mode batch -nojournal -nolog -source scripts/create_vivado_project.tcl
vivado -mode batch -nojournal -log build/vivado_project.log -source scripts/verify_vivado_project.tcl
```

`verify_vivado_project.tcl` her benzetim setini, tasarım run'ını ve gate-level benzetimi çalıştırır ve onlarca
dakika sürer; `-tclargs sim|runs|gate` yalnızca bir bölümü çalıştırır. Gate-level replay betikleri
(`gate_replay.py`, `system_replay.py`, `gate_timing_rerun.ps1`, `xsim_crosscheck.ps1`, `gate_cell_check.py`) bu
Vivado akışlarının ürettiği netlist'lere ihtiyaç duyar; yalnızca yeni bir klondan çalıştırılamaz.

## Teknik Belgeler

| Yol | İçerik |
|---|---|
| `src/` | sentezlenebilir VHDL-2008, 14 dosya; `parkcore_pkg.vhd` tipleri, genişlikleri ve sabitleri tutar |
| `tb/` | kendi kendini denetleyen testbench'ler `tb_<birim>.vhd`, ortak destek paketi ve adaptörler |
| `tb/gate/` | Verilog timing replay testbench'leri ve bağımsız hücre modelleri |
| `tb/waves/` | kaydedilmiş GTKWave (`.gtkw`) ve Vivado (`.wcfg`) dalga görünümleri |
| `constraints/` | `parkcore_top.xdc` (clock, synchronizer'lara giden false path'ler), `parkcore_ooc.xdc` (out-of-context clock ve reset giriş gecikmesi) |
| `scripts/` | regresyon, mutation, FSM denetimi, Vivado ve replay betikleri |
| `docs/images/` | bu README'deki şekiller |
| `docs/reports/` | İngilizce ve Türkçe teknik raporlar (PDF) |
| `vhdl_ls.toml` | VHDL dil sunucusu için kütüphane eşlemesi (yalnızca editör analizi) |

Kaynak yorumları Türkçedir; tanımlayıcılar, dosya adları ve komutlar İngilizcedir. Bazı yorumlar özel
geliştirme kayıtlarındaki kodlara, örneğin tasarım kararlarına (`D-0xx`) ve varsayımlara (`A08`, `A09`), ayrıca
bu depoda bulunmayan, `docs/` altındaki planlama belgelerine atıf yapar. Teknik raporlar tasarım varsayımlarını
ve başlıca tasarım kararlarını açıklar, ancak bu kodları listelemez.

Teknik raporlar gereksinimleri, mimariyi, FSM tasarımını, zamanlamayı, doğrulamayı ve gerçekleme sonuçlarını
ayrıntılı olarak ele alır:

- [Technical report (English, PDF)](docs/reports/ParkCore_Technical_Report_EN.pdf)
- [Teknik rapor (Türkçe, PDF)](docs/reports/ParkCore_Technical_Report_TR.pdf)

## Bilinen Sınırlamalar

- **Donanımda doğrulama yok.** Tasarım bir FPGA üzerinde çalıştırılmadı. Timing, temsilî bir cihazdaki
  out-of-context implementasyonun modül portlarında biter; bir kart tasarımı kendi pin, I/O ve reset
  kısıtlarına ihtiyaç duyar.
- **İki sensör her aracı ayıramaz.** İki araç arasındaki boşluk A–B aralığından kısaysa bölge aralarında hiç
  boşalmaz ve alarm olmadan tek araç sayılırlar. Bu sensör izi, aralıktan fazla geri gidip yeniden ilerleyen
  tek bir aracın iziyle aynıdır; tampon tampona iki araç da tek uzun bir araç gibi görünür. Bu yüzden iki
  sensör bu durumları birbirinden ayıramaz. A–B aralığından kısa bir araç sayılmaz. Ayrı bir yakın takip
  deneyinde ölçüldü; kırmızı ışık bir aracı fiziksel olarak durduramaz.
- **Araç tanıma yok.** Araçlar sayılır, tanınmaz. Atanan kat bir öneridir; kontrolcü bir aracın gerçekte hangi
  kata gittiğini bilemez ve rezervasyon olmadan rampadaki birkaç araç aynı kata yönlendirilebilir. Bir kat
  kapasitesini aşınca `OVER_CAPACITY` bildirilir.
- **Algılanamayan sensör hataları.** Sürekli pasif kalan bir sensör her durumda algılanamaz.
- **Bariyer çıkışları komuttur.** Kol konumu geri bildirimi yoktur.
- **Önerilen kat anlık müsaitlik değildir.** Gösterge önerisi son kabulün katıdır.
- **16×255'te küçük timing payları.** En büyük yapılandırmalar 100 MHz'i küçük ve yerleşime bağlı paylarla
  sağlar (rezervasyonla +0,005 ns); bu payı doluluk sayaçlarına giden reset yolu belirler.
- **Reset varsayımları.** `rst`, `clk` ile senkron olmalıdır; bir kart tasarımı bir reset synchronizer eklemeli
  ve reset giriş timing'ini yeniden denetlemelidir.
- **Biçimsel doğrulama yok.** Doğruluk biçimsel ispatla değil, benzetim, mutation testi ve statik timing
  analiziyle desteklenir.
- **Lisans.** Henüz bir lisans seçilmedi; bir lisans eklenene kadar bütün hakları saklıdır.
