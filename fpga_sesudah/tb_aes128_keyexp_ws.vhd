-- Testbench key expansion AES-128 dengan masking pada arsitektur word-serial.
-- Dua kunci uji x mask_en {1,0}: periksa K0..K10, share0/share1, indeks, done, busy; total <= 800 siklus clock.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.tb_vectors_pkg.all;

entity tb_aes128_keyexp_ws is end entity;

architecture sim of tb_aes128_keyexp_ws is
    signal clk         : std_logic := '0';
    signal rst         : std_logic := '1';
    signal start       : std_logic := '0';
    signal mask_en     : std_logic := '1';
    signal key_in      : std_logic_vector(127 downto 0) := (others => '0');
    signal round_key   : std_logic_vector(127 downto 0);
    signal share0_out  : std_logic_vector(127 downto 0);
    signal share1_out  : std_logic_vector(127 downto 0);
    signal round_index : std_logic_vector(3 downto 0);
    signal valid, done, busy : std_logic;
    signal finished    : boolean := false;
    constant ZERO128   : std_logic_vector(127 downto 0) := (others => '0');
begin
    clk <= not clk after 10 ns when not finished else '0';

    dut : entity work.aes128_keyexp_ws
        port map (
            clk => clk, rst => rst, start => start, mask_en => mask_en,
            key_in => key_in, round_key => round_key, round_index => round_index,
            valid => valid, done => done, busy => busy,
            share0_out => share0_out, share1_out => share1_out
        );

    process
        variable expected : keys_t;
        variable waits, total : natural;
    begin
        wait for 85 ns;
        wait until falling_edge(clk);
        rst <= '0';
        for me in 1 downto 0 loop
            for test_no in 1 to 2 loop
                if test_no = 1 then expected := KEYS_NIST; else expected := KEYS_SEQ; end if;
                if me = 1 then mask_en <= '1'; else mask_en <= '0'; end if;

                wait until falling_edge(clk);
                key_in <= expected(0);
                start  <= '1';
                wait until rising_edge(clk);
                wait for 1 ns;
                assert valid = '1' and round_index = x"0" and round_key = expected(0) and busy = '1'
                    report "ERROR di K0" severity failure;
                assert (share0_out xor share1_out) = expected(0)
                    report "ERROR: share0 xor share1 /= K0" severity failure;
                if me = 1 then
                    assert share0_out /= ZERO128
                        report "ERROR: share0 nol saat mask_en=1 di K0" severity failure;
                else
                    assert share0_out = ZERO128 and share1_out = expected(0)
                        report "ERROR: share tidak unmasked saat mask_en=0 di K0" severity failure;
                end if;
                start <= '0';
                total := 0;

                for i in 1 to 10 loop
                    waits := 0;
                    loop
                        wait until rising_edge(clk);
                        wait for 1 ns;
                        waits := waits + 1;
                        total := total + 1;
                        exit when valid = '1';
                        assert waits < 100 report "ERROR: timeout key expansion" severity failure;
                    end loop;
                    assert round_key = expected(i)
                        report "ERROR: round key salah pada K" & integer'image(i)
                        & " = " & to_hex(round_key) severity failure;
                    assert (share0_out xor share1_out) = expected(i)
                        report "ERROR: share0 xor share1 mismatch pada K" & integer'image(i) severity failure;
                    if me = 1 then
                        assert share0_out /= ZERO128
                            report "ERROR: share0 nol saat mask_en=1 pada K" & integer'image(i) severity failure;
                    else
                        assert share0_out = ZERO128 and share1_out = expected(i)
                            report "ERROR: share tidak unmasked saat mask_en=0 pada K" & integer'image(i) severity failure;
                    end if;
                    assert unsigned(round_index) = to_unsigned(i, 4)
                        report "ERROR: round index salah" severity failure;
                    if i = 10 then
                        assert done = '1' report "ERROR: DONE tidak aktif di K10" severity failure;
                    else
                        assert done = '0' and busy = '1'
                            report "ERROR: busy/done saat ronde berjalan" severity failure;
                    end if;
                end loop;
                assert total <= 800 report "ERROR: terlalu lambat, total clock = " & integer'image(total) severity failure;
                report "PASS: kunci uji " & integer'image(test_no) & " mask_en=" & integer'image(me) &
                       " total clock sampai K10 = " & integer'image(total) severity note;
                wait until rising_edge(clk);
                wait for 1 ns;
                assert busy = '0' report "ERROR: busy tidak turun setelah done" severity failure;
            end loop;
        end loop;
        report "PASS: AES-128 Key Expansion MASKED word-serial (4 skenario x 11 round key + share check)" severity note;
        finished <= true;
        wait;
    end process;
end architecture sim;
