-- En az araç bulunan katı bulur ve bir araç kabul edildiğinde onu saklar.
-- Bütün katların kapasitesi aynı olduğundan "en az araç", "en çok boş yer" ve
-- "en düşük yüzde" her zaman aynı katı seçer.
--
-- G_RESERVATION_EN = false (varsayılan, gereksinimlerdeki kural): yalnızca bir katta bulunan
-- araçlar sayılır. Rezervasyon lojiği hiç oluşturulmaz.
-- G_RESERVATION_EN = true (isteğe bağlı, D-034): yoldaki araçlar da sayılır.
--   yük          = kattaki araçlar + rezervasyonlar; dolu bir kat hiçbir zaman seçilmez
--   oluşturma    ataması olan bir araç giriş geçişini tamamladığında
--   bırakma      bir kata herhangi bir araç vardığında o katın bir rezervasyonu silinir
--   hepsini silme reset ile; rampalar boşken; ya da garajda yer olduğu hâlde rezervasyonlarla
--                hiçbir kat kapasitesinin altında görünmediğinde: o zaman bazıları kesinlikle eskimiştir
-- Girişte geri dönen bir aracın hiçbir zaman rezervasyonu olmaz. Araçlar tanınmaz;
-- bu yüzden rezervasyon yalnızca bir tavsiyedir: seçilen katı değiştirir, hiçbir zaman
-- bir sayıyı, kabulü ya da bir bariyeri değiştirmez.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.parkcore_pkg.all;

entity floor_allocator is
  generic (
    G_FLOORS         : t_floors         := 3;
    G_FLOOR_CAPACITY : t_floor_capacity := 10;
    G_RESERVATION_EN : boolean          := false
  );
  port (
    clk             : in  std_logic;
    rst             : in  std_logic;
    admit           : in  std_logic;   -- bir clock: mevcut seçimi sakla
    floor_counts    : in  unsigned(G_FLOORS * floor_count_width(G_FLOOR_CAPACITY) - 1 downto 0);
    -- Yalnızca G_RESERVATION_EN true ise kullanılır
    entry_clear     : in  std_logic := '1';   -- seviye: giriş bölgesinde kimse yok
    entry_passed    : in  std_logic := '0';   -- bir clock: araç içeri girdi
    floor_passed    : in  std_logic_vector(G_FLOORS - 1 downto 0) := (others => '0');   -- varışlar
    ramps_empty     : in  std_logic := '1';   -- seviye: transit sayısı 0
    has_space       : in  std_logic := '0';   -- seviye: bir araç kabul edilebilir
    floor_available : out std_logic;   -- 0: hiçbir katta boş yer yok
    assigned_floor  : out unsigned(floor_index_width(G_FLOORS) - 1 downto 0);   -- 0 = 1. kat
    assigned_valid  : out std_logic    -- reset'ten beri bir atama yapıldı
  );
end entity floor_allocator;

architecture rtl of floor_allocator is
  constant C_FLOOR_W : positive := floor_count_width(G_FLOOR_CAPACITY);

  -- Bir katın arama anahtarı: sayısı ya da "dolu" & rezervasyonlarla birlikte yük
  function key_width return positive is
  begin
    if G_RESERVATION_EN then
      return C_FLOOR_W + 2;
    end if;
    return C_FLOOR_W;
  end function key_width;

  constant C_KEY_W : positive := key_width;

  signal search_keys : unsigned(G_FLOORS * C_KEY_W - 1 downto 0) := (others => '0');

  signal best_floor   : unsigned(assigned_floor'range);
  signal available    : std_logic;
  signal store_choice : std_logic;           -- bir clock: best_floor'u sakla

  function count_of(counts : unsigned; n : natural) return unsigned is
  begin
    return counts((n + 1) * C_FLOOR_W - 1 downto n * C_FLOOR_W);
  end function count_of;

  function key_of(keys : unsigned; n : natural) return unsigned is
  begin
    return keys((n + 1) * C_KEY_W - 1 downto n * C_KEY_W);
  end function key_of;

  -- ('0' & x) + y ile aynı sonucu verir.
  -- Bilerek kapılarla yazılmıştır (D-042): Vivado toplamı böylece bir CARRY4 zinciri yerine
  -- LUT'larla kurar; XSim 2022.2 CARRY4 zincirini timing ile doğru simüle etmez. Bunun yerine
  -- + kullanmayın.
  function sum_in_luts(x, y : unsigned) return unsigned is
    alias a : unsigned(x'length - 1 downto 0) is x;
    alias b : unsigned(x'length - 1 downto 0) is y;
    variable result : unsigned(x'length downto 0);
    variable carry  : std_logic := '0';
  begin
    for i in a'reverse_range loop
      result(i) := a(i) xor b(i) xor carry;
      carry     := (a(i) and b(i)) or (carry and (a(i) or b(i)));
    end loop;
    result(x'length) := carry;
    return result;
  end function sum_in_luts;
begin

  g_counts_only : if not G_RESERVATION_EN generate
    search_keys  <= floor_counts;
    store_choice <= admit and available;
  end generate g_counts_only;

  g_reservation : if G_RESERVATION_EN generate
    constant C_RESERVED_MAX : positive := 2 ** C_FLOOR_W - 1;
    type t_reserved is array (0 to G_FLOORS - 1) of natural range 0 to C_RESERVED_MAX;

    signal reserved          : t_reserved := (others => 0);
    signal entering_assigned : std_logic := '0';   -- giriş bölgesindeki aracın ataması var
    signal create            : std_logic;
    signal create_old        : std_logic := '0';
    -- Bir clock önceki değerler, hepsi aynı kenarda alınır
    signal keys              : unsigned(search_keys'range) := (others => '0');
    signal ramps_empty_s     : std_logic := '1';
    signal has_space_s       : std_logic := '0';
    signal overbooked        : std_logic;          -- hiçbir kat kapasitesinin altında değil
    signal clear_all         : std_logic;
  begin

    create <= entry_passed and entering_assigned;

    p_overbooked : process (all)
    begin
      overbooked <= '1';
      for n in 0 to G_FLOORS - 1 loop
        if key_of(keys, n) < G_FLOOR_CAPACITY then
          overbooked <= '0';
        end if;
      end loop;
    end process p_overbooked;

    -- Eskimiş rezervasyonlar yoksa bütün katların yükleri toplamı en fazla toplam sayı
    -- kadardır; bu yüzden overbooked ve has_space aynı anda 1 olamaz. Son clock'ta yapılan
    -- bir rezervasyon önceki değerlerde henüz yoktur ve onlar tarafından silinmemelidir.
    clear_all <= (ramps_empty_s or (overbooked and has_space_s)) and not create_old;

    p_reserve : process (clk)
      variable value : natural range 0 to C_RESERVED_MAX;
      variable full  : std_logic;
    begin
      if rising_edge(clk) then
        if rst = '1' then
          reserved          <= (others => 0);
          entering_assigned <= '0';
          store_choice      <= '0';
          create_old        <= '0';
          keys              <= (others => '0');
          ramps_empty_s     <= '1';
          has_space_s       <= '0';
        else
          if admit = '1' and available = '1' then
            entering_assigned <= '1';
          elsif entry_clear = '1' then
            entering_assigned <= '0';
          end if;

          -- Anahtarlar bir clock eskidir; bu yüzden seçim bir clock sonra saklanır. Böylece seçim,
          -- aracın kabul edildiği clock'taki sayılara dayanır.
          store_choice <= admit and available;

          -- Bir clock'taki olayların sırası: silme, sonra bırakma, sonra oluşturma
          create_old <= create;
          for n in 0 to G_FLOORS - 1 loop
            value := reserved(n);
            if clear_all = '1' then
              value := 0;
            end if;
            if floor_passed(n) = '1' and value > 0 then
              if not (create = '1' and assigned_floor = n) then
                value := value - 1;            -- aksi hâlde biri bırakılır, biri oluşturulur
              end if;
            elsif create = '1' and assigned_floor = n and value < C_RESERVED_MAX then
              value := value + 1;
            end if;
            reserved(n) <= value;

            full := '0';
            if count_of(floor_counts, n) >= G_FLOOR_CAPACITY then
              full := '1';
            end if;
            keys((n + 1) * C_KEY_W - 1 downto n * C_KEY_W)
              <= full & sum_in_luts(count_of(floor_counts, n), to_unsigned(reserved(n), C_FLOOR_W));
          end loop;
          ramps_empty_s <= ramps_empty;
          has_space_s   <= has_space;
        end if;
      end if;
    end process p_reserve;

    search_keys <= keys;

  end generate g_reservation;

  -- Bütün kat çiftlerini aynı anda karşılaştırır; her karşılaştırmada bir kat kaybeder.
  -- Üstteki kat yalnızca kesinlikle daha boşsa kazanır; böylece eşitlikte küçük numaralı
  -- kat kalır. Tam olarak bir kat, yani kazanan, hiçbir karşılaştırmayı kaybetmez.
  p_search : process (all)
    variable is_best : std_logic_vector(0 to G_FLOORS - 1);
    variable winner  : unsigned(best_floor'range);
  begin
    is_best := (others => '1');
    for low in 0 to G_FLOORS - 2 loop
      for high in low + 1 to G_FLOORS - 1 loop
        if key_of(search_keys, high) < key_of(search_keys, low) then
          is_best(low) := '0';
        else
          is_best(high) := '0';
        end if;
      end loop;
    end loop;

    winner := (others => '0');
    for n in 0 to G_FLOORS - 1 loop
      if is_best(n) = '1' then          -- yalnızca bir n için doğru, bu yüzden "or" onu seçer
        winner := winner or to_unsigned(n, winner'length);
      end if;
    end loop;
    best_floor <= winner;
  end process p_search;

  -- Herhangi bir katta boş yer varsa en boş katta da vardır. Bu yüzden available 1 iken
  -- best_floor hiçbir zaman dolu bir kat değildir.
  p_available : process (all)
  begin
    available <= '0';
    for n in 0 to G_FLOORS - 1 loop
      if count_of(floor_counts, n) < G_FLOOR_CAPACITY then
        available <= '1';
      end if;
    end loop;
  end process p_available;

  p_store : process (clk)
  begin
    if rising_edge(clk) then
      if rst = '1' then
        assigned_floor <= (others => '0');
        assigned_valid <= '0';
      elsif store_choice = '1' then
        assigned_floor <= best_floor;
        assigned_valid <= '1';
      end if;
    end if;
  end process p_store;

  floor_available <= available;

end architecture rtl;
