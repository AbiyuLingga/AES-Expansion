-- Mengirimkan status tunggu KEY1 atau hasil AES lengkap sebagai ASCII.
-- Mode send_wait_msg: R:WAIT_KEY1 CR LF (13 byte).
-- Mode start_dump    :
--   K00..K10:32_HEX CR LF (11 round key hasil rekombinasi)
--   A00..A10:32_HEX CR LF (11 share 0 aktual dari FPGA)
--   B00..B10:32_HEX CR LF (11 share 1 aktual dari FPGA)
--   M:<mask_flag>:<4_HEX_CYCLES> CR LF (telemetri perangkat keras DE1)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity aes_uart_dump is
    generic (CLOCK_HZ : positive := 50000000; BAUD_RATE : positive := 115200);
    port (
        clk           : in  std_logic;
        rst           : in  std_logic;
        start_dump    : in  std_logic; -- Pulsa tunggal setelah bank siap.
        send_wait_msg : in  std_logic; -- Pulsa tunggal untuk mengirim R:WAIT_KEY1\r\n.
        mask_flag     : in  std_logic;
        exec_cycles   : in  std_logic_vector(15 downto 0);
        round_sel     : out std_logic_vector(3 downto 0);
        bank_sel      : out std_logic_vector(1 downto 0); -- 00=K, 01=A(share 0), 10=B(share 1).
        key_data      : in  std_logic_vector(127 downto 0);
        dump_busy     : out std_logic;
        uart_txd      : out std_logic
    );
end entity aes_uart_dump;

architecture rtl of aes_uart_dump is
    type state_t is (D_IDLE, D_PREP, D_WAIT, D_ADVANCE);
    type mode_t  is (M_WAIT_MSG, M_KEYS, M_META);
    signal state    : state_t := D_IDLE;
    signal mode     : mode_t  := M_KEYS;
    signal bank_idx : integer range 0 to 2 := 0;
    signal round_no : integer range 0 to 10 := 0;
    signal char_pos : integer range 0 to 37 := 0;
    signal tx_byte  : std_logic_vector(7 downto 0) := x"00";
    signal tx_send  : std_logic := '0';
    signal tx_busy, tx_done : std_logic;

    function nibble_to_ascii(n: std_logic_vector(3 downto 0))
        return std_logic_vector is
        variable v : integer;
    begin
        v := to_integer(unsigned(n));
        if v <= 9 then
            return std_logic_vector(to_unsigned(48+v,8));
        else
            return std_logic_vector(to_unsigned(65+v-10,8));
        end if;
    end function;
begin
    round_sel <= std_logic_vector(to_unsigned(round_no,4));
    bank_sel  <= std_logic_vector(to_unsigned(bank_idx,2));
    dump_busy <= '0' when state = D_IDLE else '1';

    u_tx: entity work.uart_tx_8n1
        generic map (CLOCK_HZ=>CLOCK_HZ, BAUD_RATE=>BAUD_RATE)
        port map (
            clk=>clk, rst=>rst, send=>tx_send,
            data_in=>tx_byte, tx=>uart_txd, busy=>tx_busy, done=>tx_done
        );

    process(clk)
        variable n : integer;
    begin
        if rising_edge(clk) then
            tx_send <= '0';
            if rst='1' then
                bank_idx <= 0;
                round_no <= 0;
                char_pos <= 0;
                mode     <= M_KEYS;
                state    <= D_IDLE;
                tx_byte  <= x"00";
            else
                case state is
                    when D_IDLE =>
                        if send_wait_msg='1' then
                            mode     <= M_WAIT_MSG;
                            char_pos <= 0;
                            state    <= D_PREP;
                        elsif start_dump='1' then
                            mode     <= M_KEYS;
                            bank_idx <= 0;
                            round_no <= 0;
                            char_pos <= 0;
                            state    <= D_PREP;
                        end if;

                    when D_PREP =>
                        if tx_busy='0' then
                            case mode is
                                when M_WAIT_MSG =>
                                    -- R:WAIT_KEY1\r\n
                                    case char_pos is
                                        when 0  => tx_byte <= x"52"; -- R
                                        when 1  => tx_byte <= x"3A"; -- :
                                        when 2  => tx_byte <= x"57"; -- W
                                        when 3  => tx_byte <= x"41"; -- A
                                        when 4  => tx_byte <= x"49"; -- I
                                        when 5  => tx_byte <= x"54"; -- T
                                        when 6  => tx_byte <= x"5F"; -- _
                                        when 7  => tx_byte <= x"4B"; -- K
                                        when 8  => tx_byte <= x"45"; -- E
                                        when 9  => tx_byte <= x"59"; -- Y
                                        when 10 => tx_byte <= x"31"; -- 1
                                        when 11 => tx_byte <= x"0D"; -- CR
                                        when 12 => tx_byte <= x"0A"; -- LF
                                        when others => tx_byte <= x"3F";
                                    end case;

                                when M_KEYS =>
                                    case char_pos is
                                        when 0 =>
                                            if bank_idx = 0 then
                                                tx_byte <= x"4B"; -- K
                                            elsif bank_idx = 1 then
                                                tx_byte <= x"41"; -- A (share 0)
                                            else
                                                tx_byte <= x"42"; -- B (share 1)
                                            end if;
                                        when 1 => tx_byte <=
                                            std_logic_vector(to_unsigned(48 + (round_no / 10), 8));
                                        when 2 => tx_byte <=
                                            std_logic_vector(to_unsigned(48 + (round_no mod 10), 8));
                                        when 3 => tx_byte <= x"3A"; -- Tanda titik dua.
                                        when 4 to 35 =>
                                            n := char_pos - 4;
                                            tx_byte <= nibble_to_ascii(
                                                key_data(127 - 4*n downto 124 - 4*n));
                                        when 36 => tx_byte <= x"0D";
                                        when 37 => tx_byte <= x"0A";
                                        when others => tx_byte <= x"3F";
                                    end case;

                                when M_META =>
                                    -- M:<0|1>:<4_HEX_CYCLES>\r\n
                                    case char_pos is
                                        when 0 => tx_byte <= x"4D"; -- M
                                        when 1 => tx_byte <= x"3A"; -- :
                                        when 2 =>
                                            if mask_flag = '1' then
                                                tx_byte <= x"31"; -- '1'
                                            else
                                                tx_byte <= x"30"; -- '0'
                                            end if;
                                        when 3 => tx_byte <= x"3A"; -- :
                                        when 4 => tx_byte <= nibble_to_ascii(exec_cycles(15 downto 12));
                                        when 5 => tx_byte <= nibble_to_ascii(exec_cycles(11 downto 8));
                                        when 6 => tx_byte <= nibble_to_ascii(exec_cycles(7 downto 4));
                                        when 7 => tx_byte <= nibble_to_ascii(exec_cycles(3 downto 0));
                                        when 8 => tx_byte <= x"0D"; -- CR
                                        when 9 => tx_byte <= x"0A"; -- LF
                                        when others => tx_byte <= x"3F";
                                    end case;
                            end case;
                            tx_send <= '1';
                            state   <= D_WAIT;
                        end if;

                    when D_WAIT =>
                        if tx_done='1' then
                            state <= D_ADVANCE;
                        end if;

                    when D_ADVANCE =>
                        case mode is
                            when M_WAIT_MSG =>
                                if char_pos = 12 then
                                    state <= D_IDLE;
                                else
                                    char_pos <= char_pos + 1;
                                    state    <= D_PREP;
                                end if;

                            when M_KEYS =>
                                if char_pos = 37 then
                                    if round_no = 10 then
                                        if bank_idx = 2 then
                                            mode     <= M_META;
                                            char_pos <= 0;
                                            state    <= D_PREP;
                                        else
                                            bank_idx <= bank_idx + 1;
                                            round_no <= 0;
                                            char_pos <= 0;
                                            state    <= D_PREP;
                                        end if;
                                    else
                                        round_no <= round_no + 1;
                                        char_pos <= 0;
                                        state    <= D_PREP;
                                    end if;
                                else
                                    char_pos <= char_pos + 1;
                                    state    <= D_PREP;
                                end if;

                            when M_META =>
                                if char_pos = 9 then
                                    state <= D_IDLE;
                                else
                                    char_pos <= char_pos + 1;
                                    state    <= D_PREP;
                                end if;
                        end case;
                end case;
            end if;
        end if;
    end process;
end architecture rtl;
