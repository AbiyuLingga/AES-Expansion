-- Testbench FSM DOM S-Box: urutan state via handshake start/ready/done, 256 byte x 3 pasang share

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.aes_masked_pkg.all;
use work.tb_vectors_pkg.all;

entity tb_dom_sbox_ctrl is end entity;

architecture sim of tb_dom_sbox_ctrl is
    signal clk : std_logic := '0';
    signal rst : std_logic := '1';
    signal finished : boolean := false;
    signal start : std_logic := '0';
    signal x0, x1 : mbyte_t := (others => '0');
    signal rnd_s : std_logic_vector(25 downto 0);
    signal rnd_m : std_logic_vector(7 downto 0);
    signal ready, done : std_logic;
    signal y0, y1 : mbyte_t;
begin
    clk <= not clk after 10 ns when not finished else '0';

    prng_s : entity work.lfsr_prng generic map (OUT_W => 26, SEED => x"0123456789ABCDEFFEDCBA9876543210")
        port map (clk => clk, rnd_out => rnd_s);
    prng_m : entity work.lfsr_prng generic map (OUT_W => 8, SEED => x"A5A5A5A55A5A5A5AC3C3C3C33C3C3C3C")
        port map (clk => clk, rnd_out => rnd_m);

    dut : entity work.dom_sbox_ctrl
        port map (clk => clk, rst => rst, start => start, x0 => x0, x1 => x1,
                  rnd => rnd_s, rnd_valid => '1', ready => ready, done => done,
                  y0 => y0, y1 => y1);

    process
        variable m : mbyte_t;
        variable n : natural;
        variable cnt : natural := 0;
    begin
        wait for 45 ns;
        wait until falling_edge(clk);
        rst <= '0';
        for rep in 0 to 2 loop
            for v in 0 to 255 loop
                wait until falling_edge(clk);
                assert ready = '1' report "ERROR: ready tidak aktif di IDLE" severity failure;
                m := rnd_m;
                x0 <= m;
                x1 <= std_logic_vector(to_unsigned(v, 8)) xor m;
                start <= '1';
                wait until falling_edge(clk);
                start <= '0';
                n := 0;
                loop
                    wait until rising_edge(clk);
                    wait for 1 ns;
                    n := n + 1;
                    exit when done = '1';
                    assert n < 30 report "ERROR: timeout S-Box FSM" severity failure;
                end loop;
                assert (y0 xor y1) = SBOX_REFERENCE(v)
                    report "ERROR: mismatch pada byte " & integer'image(v) severity failure;
                wait until rising_edge(clk);
                cnt := cnt + 1;
            end loop;
        end loop;
        report "PASS: DOM S-Box + FSM benar untuk " & integer'image(cnt) & " vektor" severity note;
        finished <= true;
        wait;
    end process;
end architecture sim;
