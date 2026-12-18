-- Çıkış FSM'i: çıkış bariyeri. Hiçbir aracı reddetmez; giriş kapısıyla ya da
-- kapasiteyle bağlantısı yoktur.
-- Bölge yalnızca iki sensör de '0' okuduğunda boştur; diğer her durumda doludur.
-- Durum adları ve geçişler: docs/architecture/FSM_DESIGN.md, bölüm 3.

library ieee;
use ieee.std_logic_1164.all;

use work.parkcore_pkg.all;

entity exit_gate_fsm is
  generic (
    G_HOLD_OPEN_MS    : t_gate_time_ms := 2000;   -- kapanmadan önce bölgenin boş kalması gereken süre
    G_CLOSE_TRAVEL_MS : t_gate_time_ms := 3000    -- kolun inme süresi
  );
  port (
    clk               : in  std_logic;
    rst               : in  std_logic;
    tick              : in  std_logic;
    sensor_a          : in  std_logic;   -- koşullandırılmış, iç taraf
    sensor_b          : in  std_logic;   -- koşullandırılmış, dış taraf
    emergency         : in  std_logic;   -- senkronize edilmiş seviye
    exit_barrier_open : out std_logic
  );
end entity exit_gate_fsm;

architecture rtl of exit_gate_fsm is

  type t_exit_state is (
    ST_CLOSED,      -- kol aşağıda, bekleniyor
    ST_OPEN,        -- bölgede araç var
    ST_HOLD_OPEN,   -- kol yukarıda, bekleme zamanlayıcısı çalışıyor; reset ve acil durumdan sonraki başlangıç da budur
    ST_CLOSING      -- kol iniyor, her algılama kolu yeniden açar
  );

  constant C_TIMER_MAX : positive := maximum(G_HOLD_OPEN_MS, G_CLOSE_TRAVEL_MS);

  signal state       : t_exit_state := ST_HOLD_OPEN;
  signal state_next  : t_exit_state;
  signal timer_ticks : natural range 0 to C_TIMER_MAX - 1 := 0;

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
        timer_ticks <= 0;
      else
        state <= state_next;
        if state_next /= state or emergency = '1' then
          timer_ticks <= 0;
        elsif (state = ST_HOLD_OPEN or state = ST_CLOSING) and tick = '1' then
          timer_ticks <= timer_ticks + 1;
        end if;
      end if;
    end if;
  end process p_state;

  -- Her durumda öncelik: acil durum ve dolu bölge kolu açar, sonra zamanlayıcılar gelir.
  p_next : process (all)
  begin
    state_next <= state;

    case state is

      when ST_CLOSED =>
        if emergency = '1' then
          state_next <= ST_HOLD_OPEN;
        elsif request = '1' then
          state_next <= ST_OPEN;
        end if;

      when ST_OPEN =>
        if zone_clear = '1' then
          state_next <= ST_HOLD_OPEN;
        end if;

      when ST_HOLD_OPEN =>
        if zone_clear = '0' then
          state_next <= ST_OPEN;
        elsif emergency = '0' and tick = '1' and timer_ticks = G_HOLD_OPEN_MS - 1 then
          state_next <= ST_CLOSING;
        end if;

      when ST_CLOSING =>
        if zone_clear = '0' then
          state_next <= ST_OPEN;
        elsif emergency = '1' then
          state_next <= ST_HOLD_OPEN;
        elsif tick = '1' and timer_ticks = G_CLOSE_TRAVEL_MS - 1 then
          state_next <= ST_CLOSED;
        end if;

    end case;
  end process p_next;

  exit_barrier_open <= '1' when state = ST_OPEN or state = ST_HOLD_OPEN else '0';

end architecture rtl;
