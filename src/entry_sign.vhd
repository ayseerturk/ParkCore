-- Girişteki kırmızı/yeşil ışık (ek özellik P3, gereksinimlerde istenmez;
-- parkcore_system içinde kullanılır).
--
-- Yeşil şu demektir: A sensöründeki araç kabul edildi, girebilir. "Kol yukarıda"
-- demek değildir: kol, girmemesi gereken bir araç için de yukarıda kalır. Kırmızı
-- "girme" demektir, hiçbir zaman "kol aşağıda" demek değildir.
--   şunlardan biri geçerliyse kırmızı: reset, acil durum, ret, garaj dolu, sayılar geçersiz,
--   girişte sensör hatası (alarm_ack'e kadar), kol aşağıda, B'de araç var ya da son araç
--   B'ye ulaştığından beri bölge boşalmadı (çok yakından takip eden araç)
--
-- Işık yalnızca okur. Bariyere hiçbir şey geri gitmez; bu yüzden kolu ne kapatabilir
-- ne de tutabilir. Sürücülere yol gösterir; onu dinlemeyen bir aracı durduramaz.
-- Hata olarak algılanmadan takılı kalan bir sensör yine de yanlış bir yeşile yol açabilir.
--
-- Yeşil, itiraz olmadan geçen iki tick'ten (1-2 ms) sonra yanar; böylece çekirdek içindeki
-- bir değişiklik hiçbir zaman kısa bir yeşil olarak görünmez. Kırmızı bir sonraki clock'ta yanar.

library ieee;
use ieee.std_logic_1164.all;

use work.parkcore_pkg.all;

entity entry_sign is
  generic (
    G_PASSAGE_TIMEOUT_MS : t_passage_time_ms := 30_000
  );
  port (
    clk           : in  std_logic;
    rst           : in  std_logic;
    tick          : in  std_logic;
    sensor_a      : in  std_logic;   -- koşullandırılmış, dış taraf
    sensor_b      : in  std_logic;   -- koşullandırılmış, iç taraf
    emergency     : in  std_logic;   -- senkronize edilmiş
    alarm_ack     : in  std_logic;   -- senkronize edilmiş
    -- Çekirdekten gelenler
    barrier_open  : in  std_logic;
    denied        : in  std_logic;
    garage_full   : in  std_logic;
    count_fault   : in  std_logic;   -- COUNT_INTEGRITY hata bayrağı
    sign_green    : out std_logic;
    sign_red      : out std_logic;   -- her zaman sign_green'in tersi
    sign_fault    : out std_logic    -- girişte sensör hatası, alarm_ack'e kadar
  );
end entity entry_sign;

architecture rtl of entry_sign is
  constant C_WAIT_TICKS : positive := 2;

  signal supervise_en    : std_logic;
  signal seq_fault       : std_logic;
  signal timeout         : std_logic;
  signal entry_fault     : std_logic := '0';
  signal await_free_zone : std_logic := '1';   -- bir araç B'ye ulaştı; bölge boşalana kadar yeşil yok
  signal permitted       : std_logic;
  signal wait_ticks      : natural range 0 to C_WAIT_TICKS := 0;
  signal green           : std_logic := '0';
  signal red             : std_logic := '1';   -- ayrı register: register ile port arasında lojik yok
begin

  -- Çekirdek bütün bölgelerin sensör hatalarını birlikte bildirir. Aynı girişlere bağlı
  -- aynı geçiş algılayıcısı, bunlardan hangisinin girişe ait olduğunu gösterir.
  supervise_en <= barrier_open or not denied;   -- çekirdekte olduğu gibi ST_DENIED durumunda 0

  entry_supervisor : entity work.passage_fsm
    generic map (G_TIMEOUT_MS => G_PASSAGE_TIMEOUT_MS)
    port map (
      clk => clk, rst => rst, tick => tick,
      sensor_a => sensor_a, sensor_b => sensor_b, supervise_en => supervise_en,
      pass_ab => open, pass_ba => open, seq_fault => seq_fault, timeout => timeout);

  permitted <= sensor_a and not sensor_b and not await_free_zone and barrier_open and not denied
               and not garage_full and not emergency
               and not count_fault and not entry_fault and not seq_fault and not timeout;

  p_sign : process (clk)
  begin
    if rising_edge(clk) then
      if rst = '1' then
        entry_fault     <= '0';
        await_free_zone <= '1';
        wait_ticks      <= 0;
        green           <= '0';
        red             <= '1';
      else
        -- fault_manager ile aynı kural: neden ortadan kalkınca alarm_ack ile silinir
        if seq_fault = '1' or timeout = '1' then
          entry_fault <= '1';
        elsif alarm_ack = '1' then
          entry_fault <= '0';
        end if;

        if sensor_b = '1' then
          await_free_zone <= '1';
        elsif sensor_a = '0' then
          await_free_zone <= '0';
        end if;

        if permitted = '0' then
          wait_ticks <= 0;
          green      <= '0';
          red        <= '1';
        elsif wait_ticks = C_WAIT_TICKS then
          green <= '1';
          red   <= '0';
        elsif tick = '1' then
          wait_ticks <= wait_ticks + 1;
        end if;
      end if;
    end if;
  end process p_sign;

  sign_green <= green;
  sign_red   <= red;
  sign_fault <= entry_fault;

end architecture rtl;
