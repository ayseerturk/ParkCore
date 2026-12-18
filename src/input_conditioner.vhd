-- Asenkron girişleri clock domain'ine alır ve kısa glitch'leri temizler.
-- Her bit: iki aşamalı synchronizer, ardından yeni bir değeri ancak G_FILTER_MS tick
-- boyunca kararlı kaldıktan sonra kabul eden bir filtre.
-- Synchronizer metastability olasılığını azaltır; onu tamamen ortadan kaldıramaz.

library ieee;
use ieee.std_logic_1164.all;

use work.parkcore_pkg.all;

entity input_conditioner is
  generic (
    G_WIDTH       : positive    := 2;
    G_FILTER_MS   : t_filter_ms := 20;    -- 0: yalnızca synchronizer
    G_RESET_VALUE : std_logic   := '1'    -- aksi kanıtlanana kadar varsayılan giriş seviyesi
  );
  port (
    clk      : in  std_logic;
    rst      : in  std_logic;
    tick     : in  std_logic;
    async_in : in  std_logic_vector(G_WIDTH - 1 downto 0);
    sync_out : out std_logic_vector(G_WIDTH - 1 downto 0)
  );
end entity input_conditioner;

architecture rtl of input_conditioner is
  signal meta_reg : std_logic_vector(G_WIDTH - 1 downto 0) := (others => G_RESET_VALUE);
  signal sync_reg : std_logic_vector(G_WIDTH - 1 downto 0) := (others => G_RESET_VALUE);

  -- Vivado'nun synchronizer aşamalarını optimize etmesini ya da birbirinden ayırmasını engeller.
  attribute ASYNC_REG : string;
  attribute ASYNC_REG of meta_reg : signal is "TRUE";
  attribute ASYNC_REG of sync_reg : signal is "TRUE";
begin

  p_synchronize : process (clk)
  begin
    if rising_edge(clk) then
      if rst = '1' then
        meta_reg <= (others => G_RESET_VALUE);
        sync_reg <= (others => G_RESET_VALUE);
      else
        meta_reg <= async_in;
        sync_reg <= meta_reg;
      end if;
    end if;
  end process p_synchronize;

  g_bypass : if G_FILTER_MS = 0 generate
    sync_out <= sync_reg;
  end generate g_bypass;

  g_filter : if G_FILTER_MS > 0 generate
    g_bit : for i in 0 to G_WIDTH - 1 generate
      signal stable_reg   : std_logic := G_RESET_VALUE;
      signal change_ticks : integer range 0 to G_FILTER_MS - 1 := 0;
    begin

      p_filter : process (clk)
      begin
        if rising_edge(clk) then
          if rst = '1' then
            stable_reg   <= G_RESET_VALUE;
            change_ticks <= 0;
          elsif sync_reg(i) = stable_reg then
            change_ticks <= 0;                  -- değişiklik yok ya da glitch bitti
          elsif tick = '1' then
            if change_ticks = G_FILTER_MS - 1 then
              stable_reg   <= sync_reg(i);      -- yeterince uzun kararlı kaldı: kabul et
              change_ticks <= 0;
            else
              change_ticks <= change_ticks + 1;
            end if;
          end if;
        end if;
      end process p_filter;

      sync_out(i) <= stable_reg;

    end generate g_bit;
  end generate g_filter;

end architecture rtl;
