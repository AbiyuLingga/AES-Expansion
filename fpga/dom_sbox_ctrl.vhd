
-- dom_sbox_ctrl: FSM pengendali DOM S-Box dengan masking, satu byte per transaksi.
-- Alur:
--   IDLE(ready=1) -start-> INPUT_CAPTURE -> RANDOM_REQ -(rnd_valid=1)->
--   PIPELINE_RUN -(stage_count=8)-> OUTPUT_CAPTURE -> DONE(done=1) -> IDLE
--
--  INPUT_CAPTURE: x0 dan x1 (share input) disimpan ke register input.
--  RANDOM_REQ: menunggu rnd_valid=1; tetap di keadaan ini jika bernilai 0.
--  PIPELINE_RUN: stage_count 0..8, yaitu 9 siklus clock sesuai jumlah register dom_sbox;
--                     Data masuk ke pipeline saat stage_count = 0.
--  OUTPUT_CAPTURE: y0 dan y1 (share output) disimpan ke register output.
--  DONE_ST: done=1 selama satu siklus clock; hasil stabil.
-- Hasil DOM S-Box dengan 9 tahap pipeline valid pada siklus clock setelah stage_count=8.

library ieee;
use ieee.std_logic_1164.all;
use work.aes_masked_pkg.all;

entity dom_sbox_ctrl is
    generic (LAT : positive := 9);   -- jumlah tahap register dom_sbox
    port (
        clk       : in  std_logic;
        rst       : in  std_logic;
        start     : in  std_logic;                        -- Pulsa satu siklus clock saat ready=1.
        x0, x1    : in  mbyte_t;
        rnd       : in  std_logic_vector(25 downto 0);
        rnd_valid : in  std_logic;
        ready     : out std_logic;
        done	   : out std_logic;
        y0, y1    : out mbyte_t
    );
end entity dom_sbox_ctrl;

architecture rtl of dom_sbox_ctrl is
    type state_t is (IDLE, INPUT_CAPTURE, RANDOM_REQ, PIPELINE_RUN, OUTPUT_CAPTURE, DONE_ST);
    signal state : state_t := IDLE;
    signal stage_count : integer range 0 to LAT-1 := 0;
    signal xr0, xr1 : mbyte_t := (others => '0');
    signal yr0, yr1 : mbyte_t := (others => '0');
    signal sb_y0, sb_y1 : mbyte_t;
    signal launch : std_logic;
begin
    launch <= '1' when (state = PIPELINE_RUN and stage_count = 0) else '0';
    ready  <= '1' when state = IDLE else '0';
    done   <= '1' when state = DONE_ST else '0';
    y0 <= yr0;
    y1 <= yr1;

    u_sbox : entity work.dom_sbox
        port map (clk => clk, rst => rst, in_valid => launch,
                  x0 => xr0, x1 => xr1, rnd => rnd,
                  out_valid => open, y0 => sb_y0, y1 => sb_y1);

    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                state       <= IDLE;
                stage_count <= 0;
            else
                case state is
                    when IDLE =>
                        if start = '1' then
                            state <= INPUT_CAPTURE;
                        end if;
                    when INPUT_CAPTURE =>
                        xr0 <= x0;
                        xr1 <= x1;
                        state <= RANDOM_REQ;
                    when RANDOM_REQ =>
                        if rnd_valid = '1' then
                            stage_count <= 0;
                            state <= PIPELINE_RUN;
                        end if;
                    when PIPELINE_RUN =>
                        if stage_count = LAT-1 then
                            stage_count <= 0;
                            state <= OUTPUT_CAPTURE;
                        else
                            stage_count <= stage_count + 1;
                        end if;
                    when OUTPUT_CAPTURE =>
                        yr0 <= sb_y0;
                        yr1 <= sb_y1;
                        state <= DONE_ST;
                    when DONE_ST =>
                        state <= IDLE;
                end case;
            end if;
        end if;
    end process;
end architecture rtl;
