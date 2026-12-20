-- Stimulus VCD setelah fitting untuk aes128_keyexp pada 50 MHz, sesuai acuan PowerPlay.
library ieee;
use ieee.std_logic_1164.all;
use work.tb_vectors_pkg.all;

entity tb_core_50mhz is end entity;

architecture sim of tb_core_50mhz is
    signal clk         : std_logic := '0';
    signal rst         : std_logic := '1';
    signal start       : std_logic := '0';
    signal key_in      : std_logic_vector(127 downto 0) := KEYS_NIST(0);
    signal round_key   : std_logic_vector(127 downto 0);
    signal round_index : std_logic_vector(3 downto 0);
    signal valid, done, busy : std_logic;
    signal finished    : boolean := false;
begin
    clk <= not clk after 10 ns when not finished else '0'; -- Tepat 50 MHz.

    dut : entity work.aes128_keyexp
        port map (
            clk => clk, rst => rst, start => start, key_in => key_in,
            round_key => round_key, round_index => round_index,
            valid => valid, done => done, busy => busy
        );

    process
    begin
        wait for 85 ns;
        wait until falling_edge(clk);
        rst <= '0';
        for t in 1 to 2 loop
            wait until falling_edge(clk);
            if t = 1 then key_in <= KEYS_NIST(0); else key_in <= KEYS_SEQ(0); end if;
            start <= '1';
            wait until rising_edge(clk);
            wait until falling_edge(clk);
            start <= '0';
            wait until done = '1';
            wait until rising_edge(clk);
        end loop;
        wait for 100 ns;
        finished <= true;
        wait;
    end process;
end architecture sim;
