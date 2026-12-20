-- Simulasi protokol UART penuh pada 1 Mbaud (FPGA fisik 115200).
-- Uji 1: otomatis K<NIST>\n dengan SW8=0 (masking aktif) -> K00..K10, A00..A10, B00..B10, M:1:xxxx
-- Uji 2: konfirmasi W<SEQ>\n dengan SW8=1 (masking nonaktif) -> R:WAIT_KEY1 -> tekan KEY1 -> K/A/B + M:0:xxxx

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.tb_vectors_pkg.all;

entity tb_full_uart is end entity;

architecture sim of tb_full_uart is
  constant BIT_TIME : time := 1000 ns;
  signal clk      : std_logic := '0';
  signal key0     : std_logic := '1';
  signal key1     : std_logic := '1';
  signal uart_rx  : std_logic := '1';
  signal uart_tx  : std_logic;
  signal led0,led1,led2,led3 : std_logic;
  signal ledr0    : std_logic;
  signal sw       : std_logic_vector(7 downto 0) := (others=>'0');
  signal sw8      : std_logic := '0'; -- '0' = masking aktif.
  signal sw9      : std_logic := '0'; -- '0' = tampilkan round key pada seven-segment.
  signal passed   : std_logic := '0';
  signal finished : boolean := false;
  signal got_wait_msg : std_logic := '0';

  procedure send_byte(signal wire : out std_logic; ch : character) is
    variable n : integer := character'pos(ch);
  begin
    wire <= '0'; wait for BIT_TIME;
    for b in 0 to 7 loop
      if (n/(2**b)) mod 2 = 1 then wire<='1'; else wire<='0'; end if;
      wait for BIT_TIME;
    end loop;
    wire<='1'; wait for BIT_TIME;
  end procedure;

  procedure send_string(signal wire : out std_logic; s : string) is
  begin
    for i in s'range loop
      send_byte(wire, s(i));
    end loop;
    send_byte(wire, character'val(10));
  end procedure;

  procedure receive_byte(signal wire : in std_logic; variable ch : out character) is
    variable n : integer;
  begin
    wait until wire='0';
    wait for BIT_TIME + BIT_TIME/2;
    n:=0;
    for b in 0 to 7 loop
      if wire='1' then n:=n+2**b; end if;
      wait for BIT_TIME;
    end loop;
    assert wire='1' report "UART stop-bit error" severity failure;
    ch:=character'val(n);
  end procedure;

  procedure receive_line(signal wire : in std_logic;
                         variable line_buf : out string(1 to 40);
                         variable line_len : out integer) is
    variable ch : character;
    variable idx : integer := 0;
  begin
    line_buf := (others => ' ');
    loop
      receive_byte(wire, ch);
      if ch = character'val(10) then
        exit;
      elsif ch /= character'val(13) then
        if idx < 40 then
          idx := idx + 1;
          line_buf(idx) := ch;
        end if;
      end if;
    end loop;
    line_len := idx;
  end procedure;

  function hex_to_slv128(s : string(1 to 32)) return std_logic_vector is
    variable res : std_logic_vector(127 downto 0) := (others => '0');
    variable v   : integer;
    variable c   : character;
  begin
    for i in 1 to 32 loop
      c := s(i);
      if c >= '0' and c <= '9' then
        v := character'pos(c) - character'pos('0');
      elsif c >= 'A' and c <= 'F' then
        v := character'pos(c) - character'pos('A') + 10;
      else
        v := 0;
      end if;
      res(127 - 4*(i-1) downto 124 - 4*(i-1)) := std_logic_vector(to_unsigned(v, 4));
    end loop;
    return res;
  end function;

begin
  clk <= not clk after 10 ns when not finished else '0';

  dut: entity work.aes_de1_fixed
    generic map(BAUD_RATE=>1000000)
    port map(
      CLOCK_50=>clk, KEY0=>key0, KEY1=>key1,
      SW0=>sw(0), SW1=>sw(1), SW2=>sw(2), SW3=>sw(3),
      SW4=>sw(4), SW5=>sw(5), SW6=>sw(6), SW7=>sw(7),
      SW8=>sw8, SW9=>sw9,
      UART_RXD=>uart_rx, UART_TXD=>uart_tx,
      LEDG0=>led0, LEDG1=>led1, LEDG2=>led2, LEDG3=>led3, LEDR0=>ledr0,
      HEX0_A=>open,HEX0_B=>open,HEX0_C=>open,HEX0_D=>open,
      HEX0_E=>open,HEX0_F=>open,HEX0_G=>open,
      HEX1_A=>open,HEX1_B=>open,HEX1_C=>open,HEX1_D=>open,
      HEX1_E=>open,HEX1_F=>open,HEX1_G=>open,
      HEX2_A=>open,HEX2_B=>open,HEX2_C=>open,HEX2_D=>open,
      HEX2_E=>open,HEX2_F=>open,HEX2_G=>open,
      HEX3_A=>open,HEX3_B=>open,HEX3_C=>open,HEX3_D=>open,
      HEX3_E=>open,HEX3_F=>open,HEX3_G=>open
    );

  sender: process
  begin
    -- Uji 1: mode otomatis K + kunci NIST, masking aktif (SW8='0').
    sw8 <= '0';
    wait for 1 us;
    send_string(uart_rx, "K2B7E151628AED2A6ABF7158809CF4F3C");

    -- Tunggu uji 1 selesai (sekitar 14 ms), lalu uji 2: W + kunci SEQ, masking nonaktif (SW8='1').
    wait for 14 ms;
    sw8 <= '1';
    wait for 5 us;
    send_string(uart_rx, "W000102030405060708090A0B0C0D0E0F");

    -- Tunggu FPGA mengirim R:WAIT_KEY1, diam 50 us lalu tekan KEY1 fisik
    wait until got_wait_msg = '1';
    wait for 50 us;
    key1 <= '0';
    wait for 2 us;
    key1 <= '1';
    wait;
  end process;

  receiver: process
    variable line_buf : string(1 to 40);
    variable line_len : integer;
    variable d0, d1   : character;
    variable a_keys, b_keys : keys_t;
    variable expected_hex   : string(1 to 32);
    constant ZERO128 : std_logic_vector(127 downto 0) := (others => '0');
  begin
    -- ===== VERIFIKASI UJI 1 (K otomatis, masking aktif) =====
    for r in 0 to 10 loop
      receive_line(uart_tx, line_buf, line_len);
      d0 := character'val(48 + r/10);
      d1 := character'val(48 + (r mod 10));
      expected_hex := to_hex(KEYS_NIST(r));
      assert line_len = 36 and line_buf(1 to 4) = ('K' & d0 & d1 & ':')
             and line_buf(5 to 36) = expected_hex
        report "Test1 K mismatch on round " & integer'image(r) & ": got " & line_buf(1 to 36)
        severity failure;
    end loop;
    for r in 0 to 10 loop
      receive_line(uart_tx, line_buf, line_len);
      d0 := character'val(48 + r/10);
      d1 := character'val(48 + (r mod 10));
      assert line_len = 36 and line_buf(1 to 4) = ('A' & d0 & d1 & ':')
        report "Test1 A header mismatch on round " & integer'image(r) severity failure;
      a_keys(r) := hex_to_slv128(line_buf(5 to 36));
      assert a_keys(r) /= ZERO128
        report "Test1 Share0 zero saat masking ON pada round " & integer'image(r) severity failure;
    end loop;
    for r in 0 to 10 loop
      receive_line(uart_tx, line_buf, line_len);
      d0 := character'val(48 + r/10);
      d1 := character'val(48 + (r mod 10));
      assert line_len = 36 and line_buf(1 to 4) = ('B' & d0 & d1 & ':')
        report "Test1 B header mismatch on round " & integer'image(r) severity failure;
      b_keys(r) := hex_to_slv128(line_buf(5 to 36));
      assert (a_keys(r) xor b_keys(r)) = KEYS_NIST(r)
        report "Test1 A xor B /= K on round " & integer'image(r) severity failure;
    end loop;
    receive_line(uart_tx, line_buf, line_len);
    assert line_len = 8 and line_buf(1 to 4) = "M:1:"
      report "Test1 metadata mismatch: got " & line_buf(1 to 10) severity failure;
    report "PASS TEST 1 (Auto K, Masking ON): meta=" & line_buf(1 to 8) severity note;

    -- ===== VERIFIKASI UJI 2 (W menunggu KEY1, masking nonaktif) =====
    receive_line(uart_tx, line_buf, line_len);
    assert line_len = 11 and line_buf(1 to 11) = "R:WAIT_KEY1"
      report "Test2 expected R:WAIT_KEY1, got " & line_buf(1 to 15) severity failure;
    got_wait_msg <= '1';
    report "PASS TEST 2a: FPGA replied R:WAIT_KEY1 and waits for KEY1 press" severity note;

    for r in 0 to 10 loop
      receive_line(uart_tx, line_buf, line_len);
      d0 := character'val(48 + r/10);
      d1 := character'val(48 + (r mod 10));
      expected_hex := to_hex(KEYS_SEQ(r));
      assert line_len = 36 and line_buf(1 to 4) = ('K' & d0 & d1 & ':')
             and line_buf(5 to 36) = expected_hex
        report "Test2 K mismatch on round " & integer'image(r) & ": got " & line_buf(1 to 36)
        severity failure;
    end loop;
    for r in 0 to 10 loop
      receive_line(uart_tx, line_buf, line_len);
      a_keys(r) := hex_to_slv128(line_buf(5 to 36));
      assert a_keys(r) = ZERO128
        report "Test2 Share0 non-zero saat masking OFF pada round " & integer'image(r) severity failure;
    end loop;
    for r in 0 to 10 loop
      receive_line(uart_tx, line_buf, line_len);
      b_keys(r) := hex_to_slv128(line_buf(5 to 36));
      assert b_keys(r) = KEYS_SEQ(r)
        report "Test2 Share1 /= K saat masking OFF pada round " & integer'image(r) severity failure;
    end loop;
    receive_line(uart_tx, line_buf, line_len);
    assert line_len = 8 and line_buf(1 to 4) = "M:0:"
      report "Test2 metadata mismatch: got " & line_buf(1 to 10) severity failure;
    assert led0 = '1' report "LEDG0 ready never asserted" severity failure;
    assert ledr0 = '0' report "LEDR0 should be OFF when SW8=1" severity failure;

    passed <= '1';
    report "PASS FULL UART (Test 1 Auto+Masked & Test 2 KEY1-Confirm+Unmasked): meta=" & line_buf(1 to 8) severity note;
    finished <= true;
    wait;
  end process;

  watchdog: process
  begin
    wait for 35 ms;
    assert passed='1' report "FAIL: Full UART protocol test timed out before 35ms" severity failure;
    wait;
  end process;
end architecture;
