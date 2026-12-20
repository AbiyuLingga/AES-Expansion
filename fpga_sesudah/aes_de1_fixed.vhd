-- Demonstrasi key expansion AES-128 pada DE1 Cyclone II melalui RS-232 dua arah.
-- Arsitektur word-serial dengan masking, core aes128_keyexp_ws (1 DOM S-Box, 1 word per iterasi).
-- SW8='0' mengaktifkan masking (bawaan); SW8='1' menonaktifkannya sebagai pembanding.
-- SW9='0' menampilkan round key pada seven-segment; SW9='1' menampilkan share 0 (SW7=0) atau share 1 (SW7=1).
-- LEDR0 menyala saat masking aktif; LEDG0 berkedip saat menunggu KEY1 pada mode W<32hex>.
-- Python -> FPGA:
--   K<32 hex>\n: jalankan key expansion langsung dan kirim hasil.
--   W<32 hex>\n: simpan kunci, balas R:WAIT_KEY1\r\n, tunggu KEY1 ditekan lalu jalankan dan kirim hasil.
-- FPGA -> Python:
--   K00..K10:<32 hex>\r\n (round key)
--   A00..A10:<32 hex>\r\n (share 0)
--   B00..B10:<32 hex>\r\n (share 1)
--   M:<mask_en>:<4 digit heksa jumlah siklus clock>\r\n

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
entity aes_de1_fixed is
  generic (BAUD_RATE : positive := 115200);
  port (
    CLOCK_50 : in std_logic;
    KEY0, KEY1 : in std_logic;
    SW0,SW1,SW2,SW3,SW4,SW5,SW6,SW7 : in std_logic;
    SW8 : in std_logic;
    SW9 : in std_logic;
    UART_RXD : in std_logic;
    UART_TXD : out std_logic;
    LEDG0,LEDG1,LEDG2,LEDG3 : out std_logic;
    LEDR0 : out std_logic;
    HEX0_A,HEX0_B,HEX0_C,HEX0_D,HEX0_E,HEX0_F,HEX0_G : out std_logic;
    HEX1_A,HEX1_B,HEX1_C,HEX1_D,HEX1_E,HEX1_F,HEX1_G : out std_logic;
    HEX2_A,HEX2_B,HEX2_C,HEX2_D,HEX2_E,HEX2_F,HEX2_G : out std_logic;
    HEX3_A,HEX3_B,HEX3_C,HEX3_D,HEX3_E,HEX3_F,HEX3_G : out std_logic
  );
end entity;
architecture rtl of aes_de1_fixed is
  type bank_t is array(0 to 10) of std_logic_vector(127 downto 0);
  type phase_t is (
    WAIT_KEY,
    SEND_WAIT_MSG, WAIT_MSG_BUSY, WAIT_MSG_DONE, WAIT_KEY1_CONFIRM,
    START_CORE, CAPTURE_KEYS,
    TRIGGER_DUMP, WAIT_DUMP_BUSY, DUMPING
  );
  signal phase : phase_t := WAIT_KEY;
  signal bank : bank_t := (others=>(others=>'0'));
  signal ready : std_logic := '0';
  signal have_key : std_logic := '0';
  signal active_key : std_logic_vector(127 downto 0) := x"2B7E151628AED2A6ABF7158809CF4F3C";
  signal key0_s1,key0_s2,key1_s1,key1_s2,key1_old : std_logic := '1';
  signal sw_s1,sw_s2 : std_logic_vector(7 downto 0) := (others=>'0');
  signal reset_core, start_pulse : std_logic;
  signal rx_byte : std_logic_vector(7 downto 0);
  signal rx_valid : std_logic;
  signal parsed_key : std_logic_vector(127 downto 0);
  signal parsed_valid : std_logic;
  signal parsed_wait_btn : std_logic;
  signal core_key : std_logic_vector(127 downto 0);
  signal core_round : std_logic_vector(3 downto 0);
  signal core_valid,core_done,core_busy : std_logic;
  signal dump_busy, dump_start, wait_msg_start : std_logic;
  signal dump_round : std_logic_vector(3 downto 0);
  signal dump_bank_sel : std_logic_vector(1 downto 0);
  signal dump_key : std_logic_vector(127 downto 0);
  signal selected : std_logic_vector(15 downto 0) := (others=>'0');
  signal hex_valid : std_logic := '0';
  signal seg0,seg1,seg2,seg3 : std_logic_vector(6 downto 0);
  signal heartbeat : unsigned(24 downto 0) := (others=>'0');
  signal sw8_s1, sw8_s2 : std_logic := '0';
  signal sw9_s1, sw9_s2 : std_logic := '0';
  signal core_sa, core_sb : std_logic_vector(127 downto 0);
  signal bank_a, bank_b : bank_t := (others=>(others=>'0'));
  signal mask_en : std_logic;
  signal latched_mask_en : std_logic := '1';
  signal exec_cycles : unsigned(15 downto 0) := (others=>'0');
  -- Indikator diagnostik bertahan hingga KEY0. LED1: tepi awal RX; LED2: byte berhasil dibaca;
  -- LED3: master key lengkap dan valid; LED0: AES selesai atau berkedip saat WAIT_KEY1.
  signal rx_input_s1, rx_input_s2, rx_input_old : std_logic := '1';
  signal rx_start_seen, rx_byte_seen : std_logic := '0';
  function seg7(x: std_logic_vector(3 downto 0)) return std_logic_vector is
  begin
    case x is
      when x"0" => return "1000000";
      when x"1" => return "1111001";
      when x"2" => return "0100100";
      when x"3" => return "0110000";
      when x"4" => return "0011001";
      when x"5" => return "0010010";
      when x"6" => return "0000010";
      when x"7" => return "1111000";
      when x"8" => return "0000000";
      when x"9" => return "0010000";
      when x"A" => return "0001000";
      when x"B" => return "0000011";
      when x"C" => return "1000110";
      when x"D" => return "0100001";
      when x"E" => return "0000110";
      when x"F" => return "0001110";
      when others => return "1111111";
    end case;
  end function;
begin
  -- Sinkronkan kontrol pengguna ke clock sistem 50 MHz.
  process(CLOCK_50)
  begin
    if rising_edge(CLOCK_50) then
      key0_s1<=KEY0; key0_s2<=key0_s1;
      key1_s1<=KEY1; key1_s2<=key1_s1; key1_old<=key1_s2;
      sw_s1<=SW7 & SW6 & SW5 & SW4 & SW3 & SW2 & SW1 & SW0;
      sw_s2<=sw_s1;
      sw8_s1<=SW8; sw8_s2<=sw8_s1;
      sw9_s1<=SW9; sw9_s2<=sw9_s1;
      heartbeat<=heartbeat+1;
      rx_input_s1 <= UART_RXD;
      rx_input_s2 <= rx_input_s1;
      rx_input_old <= rx_input_s2;
      if reset_core='1' then
        rx_start_seen <= '0';
        rx_byte_seen <= '0';
      else
        if rx_input_old='1' and rx_input_s2='0' then rx_start_seen <= '1'; end if;
        if rx_valid='1' then rx_byte_seen <= '1'; end if;
      end if;
    end if;
  end process;
  reset_core     <= not key0_s2;
  mask_en        <= not sw8_s2;
  start_pulse    <= '1' when phase=START_CORE else '0';
  dump_start     <= '1' when phase=TRIGGER_DUMP else '0';
  wait_msg_start <= '1' when phase=SEND_WAIT_MSG else '0';

  u_rx : entity work.uart_rx_8n1
    generic map(CLOCK_HZ=>50000000, BAUD_RATE=>BAUD_RATE)
    port map(clk=>CLOCK_50,rst=>reset_core,rx=>UART_RXD,
             data_out=>rx_byte,data_valid=>rx_valid);
  u_parse : entity work.uart_key_parser
    port map(clk=>CLOCK_50,rst=>reset_core,byte_in=>rx_byte,
             byte_valid=>rx_valid,key_value=>parsed_key,
             key_valid=>parsed_valid,key_wait_btn=>parsed_wait_btn);
  u_aes : entity work.aes128_keyexp_ws
    port map(clk=>CLOCK_50,rst=>reset_core,start=>start_pulse,mask_en=>mask_en,key_in=>active_key,
             round_key=>core_key,round_index=>core_round,
             valid=>core_valid,done=>core_done,busy=>core_busy,
             share0_out=>core_sa,share1_out=>core_sb);

  process(bank, bank_a, bank_b, dump_round, dump_bank_sel)
    variable r_idx : integer;
  begin
    r_idx := to_integer(unsigned(dump_round));
    if r_idx <= 10 then
      case dump_bank_sel is
        when "00"   => dump_key <= bank(r_idx);
        when "01"   => dump_key <= bank_a(r_idx);
        when "10"   => dump_key <= bank_b(r_idx);
        when others => dump_key <= (others => '0');
      end case;
    else
      dump_key <= (others => '0');
    end if;
  end process;

  u_uart_dump : entity work.aes_uart_dump
    generic map(CLOCK_HZ=>50000000,BAUD_RATE=>BAUD_RATE)
    port map(
      clk           => CLOCK_50,
      rst           => reset_core,
      start_dump    => dump_start,
      send_wait_msg => wait_msg_start,
      mask_flag     => latched_mask_en,
      exec_cycles   => std_logic_vector(exec_cycles),
      round_sel     => dump_round,
      bank_sel      => dump_bank_sel,
      key_data      => dump_key,
      dump_busy     => dump_busy,
      uart_txd      => UART_TXD
    );

  -- FSM kendali mendukung eksekusi otomatis (K) dan konfirmasi fisik KEY1 (W).
  process(CLOCK_50)
  begin
    if rising_edge(CLOCK_50) then
      if reset_core='1' then
        phase           <= WAIT_KEY;
        bank            <= (others=>(others=>'0'));
        bank_a          <= (others=>(others=>'0'));
        bank_b          <= (others=>(others=>'0'));
        ready           <= '0';
        have_key        <= '0';
        latched_mask_en <= '1';
        exec_cycles     <= (others=>'0');
        active_key      <= x"2B7E151628AED2A6ABF7158809CF4F3C";
      else
        case phase is
          when WAIT_KEY =>
            if parsed_valid='1' then
              active_key <= parsed_key;
              have_key   <= '1';
              bank       <= (others=>(others=>'0'));
              bank_a     <= (others=>(others=>'0'));
              bank_b     <= (others=>(others=>'0'));
              ready      <= '0';
              if parsed_wait_btn='1' then
                phase <= SEND_WAIT_MSG;
              else
                phase <= START_CORE;
              end if;
            elsif key1_old='1' and key1_s2='0' then
              if have_key='0' then
                if sw_s2(7)='1' then
                  active_key <= x"000102030405060708090A0B0C0D0E0F";
                else
                  active_key <= x"2B7E151628AED2A6ABF7158809CF4F3C";
                end if;
              end if;
              ready  <= '0';
              bank   <= (others=>(others=>'0'));
              bank_a <= (others=>(others=>'0'));
              bank_b <= (others=>(others=>'0'));
              phase  <= START_CORE;
            end if;

          when SEND_WAIT_MSG =>
            phase <= WAIT_MSG_BUSY;

          when WAIT_MSG_BUSY =>
            if dump_busy='1' then phase <= WAIT_MSG_DONE; end if;

          when WAIT_MSG_DONE =>
            if dump_busy='0' then phase <= WAIT_KEY1_CONFIRM; end if;

          when WAIT_KEY1_CONFIRM =>
            if key1_old='1' and key1_s2='0' then
              phase <= START_CORE;
            elsif parsed_valid='1' then
              -- Terima kunci baru saat demonstrasi diulang dari laptop.
              active_key <= parsed_key;
              have_key   <= '1';
              ready      <= '0';
              if parsed_wait_btn='1' then
                phase <= SEND_WAIT_MSG;
              else
                phase <= START_CORE;
              end if;
            end if;

          when START_CORE =>
            latched_mask_en <= mask_en;
            exec_cycles     <= (others=>'0');
            phase           <= CAPTURE_KEYS;

          when CAPTURE_KEYS =>
            if core_valid='1' then
              bank(to_integer(unsigned(core_round)))   <= core_key;
              bank_a(to_integer(unsigned(core_round))) <= core_sa;
              bank_b(to_integer(unsigned(core_round))) <= core_sb;
            end if;
            if core_done='1' then
              ready <= '1';
              phase <= TRIGGER_DUMP;
            else
              exec_cycles <= exec_cycles + 1;
            end if;

          when TRIGGER_DUMP =>
            phase <= WAIT_DUMP_BUSY;

          when WAIT_DUMP_BUSY =>
            if dump_busy='1' then phase <= DUMPING; end if;

          when DUMPING =>
            if dump_busy='0' then phase <= WAIT_KEY; end if;
        end case;
      end if;
    end if;
  end process;

  -- Tampilan seven-segment DE1: SW6..3 round (0..10), SW2..0 halaman (0..7),
  -- SW9=0 menampilkan round key, SW9=1 share 0 (SW7=0) atau share 1 (SW7=1).
  process(bank,bank_a,bank_b,sw_s2,sw9_s2,ready)
    variable nr,pg:integer;
    variable src : std_logic_vector(127 downto 0);
  begin
    selected<=(others=>'0');
    hex_valid<='0';
    nr:=to_integer(unsigned(sw_s2(6 downto 3)));
    pg:=to_integer(unsigned(sw_s2(2 downto 0)));
    if ready='1' and nr<=10 then
      if sw9_s2='1' then
        if sw_s2(7)='1' then src:=bank_b(nr); else src:=bank_a(nr); end if;
      else
        src:=bank(nr);
      end if;
      selected<=src(127-16*pg downto 112-16*pg);
      hex_valid<='1';
    end if;
  end process;
  seg0<=seg7(selected(3 downto 0)) when hex_valid='1' else seg7(x"8");
  seg1<=seg7(selected(7 downto 4)) when hex_valid='1' else seg7(x"2");
  seg2<=seg7(selected(11 downto 8)) when hex_valid='1' else seg7(x"1");
  seg3<=seg7(selected(15 downto 12)) when hex_valid='1' else seg7(x"F");
  LEDG0 <= heartbeat(23) when phase = WAIT_KEY1_CONFIRM else ready;
  LEDG1 <= rx_start_seen;
  LEDG2 <= rx_byte_seen;
  LEDG3 <= have_key;
  LEDR0 <= mask_en;
  HEX0_A<=seg0(0); HEX0_B<=seg0(1); HEX0_C<=seg0(2);
  HEX0_D<=seg0(3); HEX0_E<=seg0(4); HEX0_F<=seg0(5); HEX0_G<=seg0(6);
  HEX1_A<=seg1(0); HEX1_B<=seg1(1); HEX1_C<=seg1(2);
  HEX1_D<=seg1(3); HEX1_E<=seg1(4); HEX1_F<=seg1(5); HEX1_G<=seg1(6);
  HEX2_A<=seg2(0); HEX2_B<=seg2(1); HEX2_C<=seg2(2);
  HEX2_D<=seg2(3); HEX2_E<=seg2(4); HEX2_F<=seg2(5); HEX2_G<=seg2(6);
  HEX3_A<=seg3(0); HEX3_B<=seg3(1); HEX3_C<=seg3(2);
  HEX3_D<=seg3(3); HEX3_E<=seg3(4); HEX3_F<=seg3(5); HEX3_G<=seg3(6);
end architecture rtl;
