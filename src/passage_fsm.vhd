-- Kat geçiş FSM'i (Floor Passage FSM): bir sensör çifti için yönü ve geçişin tamamlanıp
-- tamamlanmadığını belirler. Giriş ve çıkış kapılarında da kullanılır.
--
-- Durum, aracın hangi taraftan geldiğini saklar; bu yüzden geri dönen bir araç, son
-- sensörden dönse bile, hiçbir zaman geçiş olayı üretmez.
-- Durum adları ve geçişler: docs/architecture/FSM_DESIGN.md, bölüm 1.

library ieee;
use ieee.std_logic_1164.all;

use work.parkcore_pkg.all;

entity passage_fsm is
  generic (
    G_TIMEOUT_MS : t_passage_time_ms := 30_000
  );
  port (
    clk          : in  std_logic;
    rst          : in  std_logic;
    tick         : in  std_logic;
    sensor_a     : in  std_logic;   -- koşullandırılmış, 1 = araç var
    sensor_b     : in  std_logic;
    supervise_en : in  std_logic;   -- 0: araç zaman aşımı olmadan bekleyebilir
    pass_ab      : out std_logic;   -- bir clock: tamamlanmış A'dan B'ye geçiş
    pass_ba      : out std_logic;   -- bir clock: tamamlanmış B'den A'ya geçiş
    seq_fault    : out std_logic;   -- bir clock: imkânsız sensör değişimi
    timeout      : out std_logic    -- seviye: G_TIMEOUT_MS boyunca ilerleme yok
  );
end entity passage_fsm;

architecture rtl of passage_fsm is

  type t_passage_state is (
    ST_RESYNC,      -- geliş yönü bilinmiyor: iki sensör de boşalana kadar bekle
    ST_CLEAR,       -- bölge boş
    ST_AB_START,    -- A'dan geldi: yalnızca A aktif
    ST_AB_MIDDLE,   -- A'dan geldi: ikisi de aktif
    ST_AB_END,      -- A'dan geldi: yalnızca B aktif
    ST_BA_START,    -- B'den geldi: yalnızca B aktif
    ST_BA_MIDDLE,   -- B'den geldi: ikisi de aktif
    ST_BA_END       -- B'den geldi: yalnızca A aktif
  );

  signal state      : t_passage_state := ST_RESYNC;
  signal state_next : t_passage_state;
  signal sensors    : std_logic_vector(1 downto 0);   -- A & B
  signal idle_ticks : integer range 0 to G_TIMEOUT_MS := 0;

begin

  sensors <= sensor_a & sensor_b;

  p_state : process (clk)
  begin
    if rising_edge(clk) then
      if rst = '1' then
        state <= ST_RESYNC;
      else
        state <= state_next;
      end if;
    end if;
  end process p_state;

  p_next : process (all)
    variable completed_ab : std_logic;
    variable completed_ba : std_logic;
    variable invalid      : std_logic;
  begin
    state_next   <= state;
    completed_ab := '0';
    completed_ba := '0';
    invalid      := '0';

    case state is

      when ST_RESYNC =>
        if sensors = "00" then
          state_next <= ST_CLEAR;
        end if;

      when ST_CLEAR =>
        case sensors is
          when "10"   => state_next <= ST_AB_START;
          when "01"   => state_next <= ST_BA_START;
          when "11"   => invalid := '1';
          when others => null;
        end case;

      when ST_AB_START =>
        case sensors is
          when "11"   => state_next <= ST_AB_MIDDLE;
          when "00"   => state_next <= ST_CLEAR;        -- vazgeçildi
          when "01"   => invalid := '1';
          when others => null;
        end case;

      when ST_AB_MIDDLE =>
        case sensors is
          when "01"   => state_next <= ST_AB_END;
          when "10"   => state_next <= ST_AB_START;     -- geri dönüyor
          when "00"   => invalid := '1';
          when others => null;
        end case;

      when ST_AB_END =>
        case sensors is
          when "00"   => state_next <= ST_CLEAR;
                         completed_ab := '1';
          when "11"   => state_next <= ST_AB_MIDDLE;    -- geri dönüyor
          when "10"   => invalid := '1';
          when others => null;
        end case;

      when ST_BA_START =>
        case sensors is
          when "11"   => state_next <= ST_BA_MIDDLE;
          when "00"   => state_next <= ST_CLEAR;        -- vazgeçildi
          when "10"   => invalid := '1';
          when others => null;
        end case;

      when ST_BA_MIDDLE =>
        case sensors is
          when "10"   => state_next <= ST_BA_END;
          when "01"   => state_next <= ST_BA_START;     -- geri dönüyor
          when "00"   => invalid := '1';
          when others => null;
        end case;

      when ST_BA_END =>
        case sensors is
          when "00"   => state_next <= ST_CLEAR;
                         completed_ba := '1';
          when "11"   => state_next <= ST_BA_MIDDLE;    -- geri dönüyor
          when "01"   => invalid := '1';
          when others => null;
        end case;

    end case;

    if invalid = '1' then
      state_next <= ST_RESYNC;
    end if;

    -- Reset önceliklidir: rst 1 iken bu modülden hiçbir olay çıkamaz.
    pass_ab   <= completed_ab and not rst;
    pass_ba   <= completed_ba and not rst;
    seq_fault <= invalid and not rst;
  end process p_next;

  -- Zamanlayıcı yalnızca bildirir. Durumu hiçbir zaman değiştirmez; böylece yavaş bir araç
  -- geçişini sonunda tamamladığında yine sayılır.
  p_timeout : process (clk)
  begin
    if rising_edge(clk) then
      if rst = '1' or supervise_en = '0' or state = ST_CLEAR or state_next /= state then
        idle_ticks <= 0;
      elsif tick = '1' and idle_ticks < G_TIMEOUT_MS then
        idle_ticks <= idle_ticks + 1;
      end if;
    end if;
  end process p_timeout;

  timeout <= '1' when idle_ticks = G_TIMEOUT_MS else '0';

end architecture rtl;
