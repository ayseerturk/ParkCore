-- Giriş FSM'i: araç kabulü ve giriş bariyeri.
--
-- Yalnızca bariyer ve kat ataması hakkında karar verir; sayım occupancy_manager'ın
-- işidir. Bölgede araç varsa kol, garaj dolu olsa bile açık kalır ya da yeniden açılır.
-- Bölge yalnızca iki sensör de '0' okuduğunda boştur; diğer her durumda doludur.
-- Durum adları ve geçişler: docs/architecture/FSM_DESIGN.md, bölüm 2.

library ieee;
use ieee.std_logic_1164.all;

use work.parkcore_pkg.all;

entity entry_gate_fsm is
  generic (
    G_HOLD_OPEN_MS    : t_gate_time_ms := 2000;   -- kapanmadan önce bölgenin boş kalması gereken süre
    G_CLOSE_TRAVEL_MS : t_gate_time_ms := 3000    -- kolun inme süresi
  );
  port (
    clk                : in  std_logic;
    rst                : in  std_logic;
    tick               : in  std_logic;
    sensor_a           : in  std_logic;   -- koşullandırılmış, dış taraf
    sensor_b           : in  std_logic;   -- koşullandırılmış, iç taraf
    emergency          : in  std_logic;   -- senkronize edilmiş seviye
    has_space          : in  std_logic;   -- garaj dolu değil ve boş bir kat var
    entry_barrier_open : out std_logic;
    entry_denied       : out std_logic;   -- bekleyen araç reddedildi
    admit              : out std_logic;   -- bir clock: kat atamasını sakla
    supervise_en       : out std_logic    -- 0: reddedilen araç zaman aşımı olmadan bekleyebilir
  );
end entity entry_gate_fsm;

architecture rtl of entry_gate_fsm is

  type t_entry_state is (
    ST_CLOSED,      -- kol aşağıda, bekleniyor
    ST_DENIED,      -- kol aşağıda, araç bekliyor, yer yok
    ST_OPEN,        -- bölgede araç var
    ST_HOLD_OPEN,   -- kol yukarıda, bekleme zamanlayıcısı çalışıyor; reset ve acil durumdan sonraki başlangıç da budur
    ST_CLOSING      -- kol iniyor, her algılama kolu yeniden açar
  );

  constant C_TIMER_MAX : positive := maximum(G_HOLD_OPEN_MS, G_CLOSE_TRAVEL_MS);

  signal state       : t_entry_state := ST_HOLD_OPEN;
  signal state_next  : t_entry_state;
  signal timer_ticks : natural range 0 to C_TIMER_MAX - 1 := 0;

  -- ST_OPEN durumunda kat ataması olmayan bir araç bekliyor
  signal unassigned      : std_logic := '0';
  signal unassigned_next : std_logic;

  signal zone_clear : std_logic;
  signal request    : std_logic;   -- yalnızca A'da araç var
begin

  zone_clear <= '1' when sensor_a = '0' and sensor_b = '0' else '0';
  request    <= '1' when sensor_a = '1' and sensor_b = '0' else '0';

  p_state : process (clk)
  begin
    if rising_edge(clk) then
      if rst = '1' then
        state       <= ST_HOLD_OPEN;
        unassigned  <= '0';
        timer_ticks <= 0;
      else
        state      <= state_next;
        unassigned <= unassigned_next;
        if state_next /= state or emergency = '1' then
          timer_ticks <= 0;
        elsif (state = ST_HOLD_OPEN or state = ST_CLOSING) and tick = '1' then
          timer_ticks <= timer_ticks + 1;
        end if;
      end if;
    end if;
  end process p_state;

  -- Acil durum ve dolu bölge, kapasiteye bakılmadan önce bariyeri açar.
  -- Acil durum ST_HOLD_OPEN durumuna götürür; bölgedeki araç bir clock sonra orada
  -- diğer gelişler gibi işlenir.
  p_next : process (all)
    variable admit_now : std_logic;
  begin
    state_next      <= state;
    unassigned_next <= unassigned;
    admit_now       := '0';

    case state is

      when ST_CLOSED =>
        if emergency = '1' then
          state_next <= ST_HOLD_OPEN;
        elsif request = '1' and has_space = '1' then
          state_next <= ST_OPEN;
          admit_now  := '1';
        elsif request = '1' then
          state_next <= ST_DENIED;
        end if;

      when ST_DENIED =>
        if emergency = '1' then
          state_next <= ST_HOLD_OPEN;
        elsif sensor_a = '0' then
          state_next <= ST_CLOSED;
        elsif request = '1' and has_space = '1' then
          state_next <= ST_OPEN;
          admit_now  := '1';
        end if;

      when ST_OPEN =>
        if zone_clear = '1' then
          state_next      <= ST_HOLD_OPEN;
          unassigned_next <= '0';
        elsif unassigned = '1' and request = '1' and has_space = '1' then
          admit_now       := '1';               -- beklerken yer açıldı
          unassigned_next <= '0';
        end if;

      when ST_HOLD_OPEN =>
        if zone_clear = '0' then
          state_next      <= ST_OPEN;
          admit_now       := request and has_space;
          unassigned_next <= request and not has_space;
        elsif emergency = '0' and tick = '1' and timer_ticks = G_HOLD_OPEN_MS - 1 then
          state_next <= ST_CLOSING;
        end if;

      when ST_CLOSING =>
        if zone_clear = '0' then
          state_next      <= ST_OPEN;
          admit_now       := request and has_space;
          unassigned_next <= request and not has_space;
        elsif emergency = '1' then
          state_next <= ST_HOLD_OPEN;
        elsif tick = '1' and timer_ticks = G_CLOSE_TRAVEL_MS - 1 then
          state_next <= ST_CLOSED;
        end if;

    end case;

    admit <= admit_now and not rst;
  end process p_next;

  entry_barrier_open <= '1' when state = ST_OPEN or state = ST_HOLD_OPEN else '0';

  -- Kol yukarıdayken tek olası ret ışıktır.
  entry_denied <= '1' when state = ST_DENIED else
                  '1' when state = ST_OPEN and unassigned = '1' and request = '1'
                           and has_space = '0' and emergency = '0' else
                  '0';

  supervise_en <= '0' when state = ST_DENIED else '1';

end architecture rtl;
