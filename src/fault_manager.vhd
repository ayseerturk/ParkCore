-- Bütün hataları yapışkan bayraklarda ve tek bir alarmda toplar.
-- Bir bayrak, nedeni sürdükçe 1'dir; neden ortadan kalktıktan sonra alarm_ack gelene kadar
-- 1 kalır. Bu yüzden COUNT_INTEGRITY yalnızca reset ile silinir, çünkü count_valid yalnızca
-- reset ile tekrar 1 olur.
-- Her hatanın kendi biti vardır; aynı anda oluşan hataların hepsi kaydedilir.

library ieee;
use ieee.std_logic_1164.all;

use work.parkcore_pkg.all;

entity fault_manager is
  generic (
    G_FLOORS : t_floors := 3
  );
  port (
    clk           : in  std_logic;
    rst           : in  std_logic;
    alarm_ack     : in  std_logic;   -- seviye: geçmiş hataları siler
    -- Her sensör çifti için bir bit: giriş kapısı, çıkış kapısı ve her kat
    seq_fault     : in  std_logic_vector(G_FLOORS + 1 downto 0);   -- bir clock
    timeout       : in  std_logic_vector(G_FLOORS + 1 downto 0);   -- seviye
    entry_pass_ba : in  std_logic;   -- bir clock: araç girişten dışarı çıktı
    exit_pass_ba  : in  std_logic;   -- bir clock: araç çıkıştan içeri girdi
    count_valid   : in  std_logic;   -- seviye
    over_capacity : in  std_logic;   -- seviye
    transit_error : in  std_logic;   -- seviye
    alarm         : out std_logic;
    fault_flags   : out std_logic_vector(C_FAULT_W - 1 downto 0)
  );
end entity fault_manager;

architecture rtl of fault_manager is
  constant C_CLEAR : std_logic_vector(C_FAULT_W - 1 downto 0) := (others => '0');

  signal faults_now : std_logic_vector(C_FAULT_W - 1 downto 0);
  signal flags      : std_logic_vector(C_FAULT_W - 1 downto 0) := (others => '0');
begin

  faults_now(C_FAULT_SEQUENCE)        <= or seq_fault;
  faults_now(C_FAULT_TIMEOUT)         <= or timeout;
  faults_now(C_FAULT_COUNT_INTEGRITY) <= not count_valid;
  faults_now(C_FAULT_OVER_CAPACITY)   <= over_capacity;
  faults_now(C_FAULT_WRONG_WAY)       <= entry_pass_ba or exit_pass_ba;
  faults_now(C_FAULT_TRANSIT)         <= transit_error;

  p_flags : process (clk)
  begin
    if rising_edge(clk) then
      if rst = '1' then
        flags <= (others => '0');
      elsif alarm_ack = '1' then
        flags <= faults_now;             -- yalnızca hâlâ var olanları tutar
      else
        flags <= flags or faults_now;
      end if;
    end if;
  end process p_flags;

  fault_flags <= flags;
  alarm       <= '1' when flags /= C_CLEAR else '0';

end architecture rtl;
