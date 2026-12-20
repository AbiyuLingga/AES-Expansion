
-- lfsr_prng: pembangkit bit pseudorandom untuk masking (LFSR Fibonacci 128 bit,
--             polinomial primitif x^128 + x^126 + x^101 + x^99 + 1, XAPP052).
-- Setiap siklus clock, LFSR dimajukan OUT_W langkah sekaligus (loop di-unroll
-- menjadi jaringan XOR), sehingga OUT_W bit di rnd_out selalu bit baru
-- (tidak saling bergeser dari siklus clock sebelumnya).

library ieee;
use ieee.std_logic_1164.all;

entity lfsr_prng is
    generic (
        OUT_W : positive range 1 to 128 := 104;
        SEED  : std_logic_vector(127 downto 0) := x"1BADB002DEADBEEF0123456789ABCDEF"
    );
    port (
        clk     : in  std_logic;
        rnd_out : out std_logic_vector(OUT_W-1 downto 0)
    );
end entity lfsr_prng;

architecture rtl of lfsr_prng is
    signal state : std_logic_vector(127 downto 0) := SEED;

    function lfsr_steps(s : std_logic_vector(127 downto 0); n : natural)
        return std_logic_vector is
        variable v  : std_logic_vector(127 downto 0);
        variable nb : std_logic;
    begin
        v := s;
        for i in 1 to n loop
            nb := v(127) xor v(125) xor v(100) xor v(98);
            v  := v(126 downto 0) & nb;
        end loop;
        return v;
    end function;
begin
    process(clk)
    begin
        if rising_edge(clk) then
            state <= lfsr_steps(state, OUT_W);
        end if;
    end process;
    rnd_out <= state(OUT_W-1 downto 0);
end architecture rtl;
