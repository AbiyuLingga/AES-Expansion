
-- aes128_keyexp_ws: key expansion AES-128 dengan masking dan arsitektur word-serial. 
--
-- Alur:
--   Key Sharing Module -> Masked Key Register -> Word Selector -> i mod 4
--   -> [i mod 4 = 0] RotWord -> DOM S-Box dengan masking (1 unit, 1 byte per transaksi)
--      -> XOR Rcon -> XOR W(i-4)        [selain itu] -> XOR W(i-4)
--   -> Round Key Share Bank -> (umpan balik); XOR kedua share -> Round Key Bank
--
-- Satu word baru per iterasi (i = 4..43) dengan satu S-Box DOM.
-- Masked Key Register memuat empat word terakhir w[i-4..i-1] untuk setiap share.
-- (win_a = share 0, win_b = share 1). Word Selector menggunakan posisi tetap:
--   w[i-4] = win(127:96) , w[i-1] = win(31:0)
-- Setiap word baru digeser masuk ke bank share round key. 
-- Setelah word keempat tiap round, jendela berisi K_r per share; XOR menghasilkan round_key.
--
-- Waktu sekitar 14 siklus clock per byte S-Box.
-- 64 siklus clock per round; K10 valid sekitar siklus clock ke-641 (12,8 us pada 50 MHz).

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.aes_masked_pkg.all;

entity aes128_keyexp_ws is
    port (
        clk         : in  std_logic;
        rst         : in  std_logic;
        start       : in  std_logic;
        mask_en     : in  std_logic;
        key_in      : in  std_logic_vector(127 downto 0);
        round_key   : out std_logic_vector(127 downto 0);
        round_index : out std_logic_vector(3 downto 0);
        valid       : out std_logic;
        done        : out std_logic;
        busy        : out std_logic;
        share0_out  : out std_logic_vector(127 downto 0);
        share1_out  : out std_logic_vector(127 downto 0)
    );
end entity aes128_keyexp_ws;

architecture rtl of aes128_keyexp_ws is
    type state_t is (IDLE, W_DECIDE, SB_START, SB_WAIT, W_XOR);
    signal state : state_t := IDLE;

    signal win_a, win_b : key128_t := (others => '0');   -- Masked Key Register (dua share).
    signal tw_a, tw_b   : mword_t  := (others => '0');   -- SubWord(RotWord(w[i-1])) pada setiap share.
    signal word_idx     : integer range 0 to 3 := 0;      -- i mod 4
    signal byte_cnt     : integer range 0 to 3 := 0;
    signal round_count  : unsigned(3 downto 0) := (others => '0');
    signal rcon_reg     : mbyte_t := x"01";

    signal out_key   : key128_t := (others => '0');
	 signal out_sa, out_sb : key128_t := (others => '0');
    signal out_index : std_logic_vector(3 downto 0) := (others => '0');
    signal out_valid, out_done : std_logic := '0';

    signal rnd_sbox_raw, rnd_sbox : std_logic_vector(25 downto 0);
    signal rnd_mask_raw, rnd_mask : std_logic_vector(127 downto 0);

    signal sb_go, sb_ready, sb_done : std_logic;
    signal sb_x0, sb_x1, sb_y0, sb_y1  : mbyte_t;
begin
    round_key   <= out_key;
    round_index <= out_index;
    valid       <= out_valid;
    done        <= out_done;
    busy        <= '0' when state = IDLE else '1';
	 share0_out  <= out_sa;
    share1_out  <= out_sb;

    -- Pembangkit bilangan pseudorandom (PRNG). 
    u_prng_sbox : entity work.lfsr_prng
        generic map (OUT_W => 26, SEED => x"9E3779B97F4A7C15F39CC0605CEDC834")
        port map (clk => clk, rnd_out => rnd_sbox_raw);
    u_prng_mask : entity work.lfsr_prng
        generic map (OUT_W => 128, SEED => x"243F6A8885A308D313198A2E03707344")
        port map (clk => clk, rnd_out => rnd_mask_raw);
    rnd_sbox <= rnd_sbox_raw when mask_en = '1' else (others => '0');
    rnd_mask <= rnd_mask_raw when mask_en = '1' else (others => '0');

    -- RotWord dan pemilih byte untuk tiap share.
    process(win_a, win_b, byte_cnt)
        variable ra, rb : mword_t;
    begin
        ra := m_rotword(win_a(31 downto 0));
        rb := m_rotword(win_b(31 downto 0));
        case byte_cnt is
            when 0      => sb_x0 <= ra(31 downto 24); sb_x1 <= rb(31 downto 24);
            when 1      => sb_x0 <= ra(23 downto 16); sb_x1 <= rb(23 downto 16);
            when 2      => sb_x0 <= ra(15 downto 8);  sb_x1 <= rb(15 downto 8);
            when others => sb_x0 <= ra(7 downto 0);   sb_x1 <= rb(7 downto 0);
        end case;
    end process;

    sb_go <= '1' when state = SB_START else '0';

    -- DOM S-Box dengan masking beserta FSM pengendalinya. 
    u_sbox : entity work.dom_sbox_ctrl
        port map (clk => clk, rst => rst, start => sb_go,
                  x0 => sb_x0, x1 => sb_x1, rnd => rnd_sbox,
                  rnd_valid => '1',          -- LFSR selalu menyediakan bit baru
                  ready => sb_ready, done => sb_done, y0 => sb_y0, y1 => sb_y1);

    -- FSM utama pada tingkat word.
    process(clk)
        variable ta, tb, na, nb, wa, wb : mword_t;
        variable sh_a, sh_b : key128_t;
    begin
        if rising_edge(clk) then
            out_valid <= '0';
            out_done  <= '0';
            if rst = '1' then
                state       <= IDLE;
                win_a       <= (others => '0');
                win_b       <= (others => '0');
                tw_a        <= (others => '0');
                tw_b        <= (others => '0');
                word_idx    <= 0;
                byte_cnt    <= 0;
                round_count <= (others => '0');
                rcon_reg    <= x"01";
                out_key     <= (others => '0');
					 out_sa <= (others => '0');
					 out_sb <= (others => '0');
                out_index   <= (others => '0');
            else
                case state is
                    when IDLE =>
                        if start = '1' then
                            -- Modul key sharing.
                            win_a       <= rnd_mask;
                            win_b       <= key_in xor rnd_mask;
                            out_key     <= key_in;
									 out_sa      <= rnd_mask;
                            out_sb      <= key_in xor rnd_mask;
                            out_index   <= x"0";
                            out_valid   <= '1';
                            round_count <= (others => '0');
                            rcon_reg    <= x"01";
                            word_idx    <= 0;
                            state       <= W_DECIDE;
                        end if;

                    when W_DECIDE =>             -- cabang "i mod 4"
                        if word_idx = 0 then
                            byte_cnt <= 0;
                            state    <= SB_START;
                        else
                            state    <= W_XOR;
                        end if;

                    when SB_START =>             -- sb_start aktif selama satu siklus clock.
                        state <= SB_WAIT;

                    when SB_WAIT =>
                        if sb_done = '1' then
                            tw_a <= tw_a(23 downto 0) & sb_y0;
                            tw_b <= tw_b(23 downto 0) & sb_y1;
                            if byte_cnt = 3 then
                                state <= W_XOR;
                            else
                                byte_cnt <= byte_cnt + 1;
                                state    <= SB_START;
                            end if;
                        end if;

                    when W_XOR =>
                        if word_idx = 0 then
                            ta := tw_a;
                            tb := tw_b xor (rcon_reg & x"000000");   -- Rcon hanya diberikan pada share 1.
                        else
                            ta := win_a(31 downto 0);                -- w[i-1]
                            tb := win_b(31 downto 0);
                        end if;
                        na := win_a(127 downto 96) xor ta;           -- XOR dengan w[i-4]
                        nb := win_b(127 downto 96) xor tb;
                        sh_a := win_a(95 downto 0) & na;             -- geser masuk jendela
                        sh_b := win_b(95 downto 0) & nb;
                        win_a <= sh_a;
                        win_b <= sh_b;
                        if word_idx = 3 then
                            out_key     <= sh_a xor sh_b;            -- rekombinasi di batas keluaran
									 out_sa      <= sh_a;
                            out_sb      <= sh_b;
                            out_index   <= std_logic_vector(round_count + 1);
                            out_valid   <= '1';
                            round_count <= round_count + 1;
                            rcon_reg    <= m_xtime(rcon_reg);
                            word_idx    <= 0;
                            if round_count = to_unsigned(9, 4) then
                                out_done <= '1';
                                state    <= IDLE;
                            else
                                state    <= W_DECIDE;
                            end if;
                        else
                            word_idx <= word_idx + 1;
                            state    <= W_DECIDE;
                        end if;
                end case;
            end if;
        end if;
    end process;
end architecture rtl;
