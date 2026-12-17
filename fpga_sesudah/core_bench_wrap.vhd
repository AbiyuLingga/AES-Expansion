-- Thin benchmark wrapper for aes128_keyexp_ws so it fits natively within
-- Cyclone II EP2C20F484C7's 315 user I/O pins (Web Edition, no VIRTUAL_PIN license)
-- while keeping round_key, share0_out, and share1_out fully preserved.
library ieee;
use ieee.std_logic_1164.all;

entity core_bench_wrap is
    port (
        clk         : in  std_logic;
        rst         : in  std_logic;
        start       : in  std_logic;
        mask_en     : in  std_logic;
        out_sel     : in  std_logic_vector(1 downto 0); -- 00=round_key, 01=share0, 10=share1
        key_in      : in  std_logic_vector(127 downto 0);
        data_out    : out std_logic_vector(127 downto 0);
        round_index : out std_logic_vector(3 downto 0);
        valid       : out std_logic;
        done        : out std_logic;
        busy        : out std_logic
    );
end entity core_bench_wrap;

architecture rtl of core_bench_wrap is
    signal rk, s0, s1 : std_logic_vector(127 downto 0);
begin
    u_core : entity work.aes128_keyexp_ws
        port map (
            clk         => clk,
            rst         => rst,
            start       => start,
            mask_en     => mask_en,
            key_in      => key_in,
            round_key   => rk,
            round_index => round_index,
            valid       => valid,
            done        => done,
            busy        => busy,
            share0_out  => s0,
            share1_out  => s1
        );

    with out_sel select
        data_out <= rk when "00",
                    s0 when "01",
                    s1 when "10",
                    rk when others;
end architecture rtl;
