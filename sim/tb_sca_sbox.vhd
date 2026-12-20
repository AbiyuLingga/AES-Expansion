-- Testbench VHDL-2008 untuk trace side-channel tanpa mengubah core: pengujian S-Box secara terpisah.
-- Bandingkan aktivitas switching register RTL (Hamming Distance dan Hamming Weight) pada:
--   1. S-Box AES tanpa masking (lib_sebelum.aes128_keyexp_pkg.aes_sbox dengan register).
--   2. DOM S-Box dengan masking, mask_en=1 (lib_sesudah.dom_sbox_ctrl + dom_sbox + lfsr_prng).
--   3. S-Box DOM pembanding, mask_en=0 (rnd=0, x0=0, x1=x).
--
-- Hasilkan dua kumpulan trace CSV per mode:
--   - sca_sbox_tvla.csv: 2000 trace (1000 x tetap 0x53 dan 1000 x acak yang diselingi).
--   - sca_sbox_cpa.csv: 2000 trace (x = d xor K_SECRET, K_SECRET=0x2B, d acak diketahui).

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

library lib_sebelum;
use lib_sebelum.aes128_keyexp_pkg.all;

library lib_sesudah;
use lib_sesudah.aes_masked_pkg.all;

entity tb_sca_sbox is
end entity tb_sca_sbox;

architecture sim of tb_sca_sbox is
    constant N_TVLA    : integer := 2000;
    constant N_CPA     : integer := 2000;
    constant N_CYCLES  : integer := 14; -- Mencakup transaksi dom_sbox_ctrl lengkap.
    constant FIXED_X   : std_logic_vector(7 downto 0) := x"53";
    constant K_SECRET  : std_logic_vector(7 downto 0) := x"2B";

    signal clk      : std_logic := '0';
    signal rst      : std_logic := '1';
    signal finished : boolean := false;

    -- Sinyal stimulus.
    signal start_sb : std_logic := '0';
    signal x_plain  : std_logic_vector(7 downto 0) := (others => '0');
    signal x0_m, x1_m : mbyte_t := (others => '0');
    signal x0_u, x1_u : mbyte_t := (others => '0');

    -- PRNG berjalan terus dan tidak direset antarjejak.
    signal rnd_sbox : std_logic_vector(25 downto 0);
    signal rnd_mask : std_logic_vector(7 downto 0);
    constant ZERO26 : std_logic_vector(25 downto 0) := (others => '0');

    -- Keluaran modul yang diuji.
    signal m_ready, m_done : std_logic;
    signal m_y0, m_y1      : mbyte_t;
    signal u_ready, u_done : std_logic;
    signal u_y0, u_y1      : mbyte_t;

    -- Tahap register S-Box baseline tanpa masking, sesuai register SubWord aes128_keyexp.
    signal base_in_reg  : std_logic_vector(7 downto 0) := (others => '0');
    signal base_out_reg : std_logic_vector(7 downto 0) := (others => '0');

    -- PRNG deterministik untuk stimulus testbench (xorshift32).
    function xorshift32(s : unsigned(31 downto 0)) return unsigned is
        variable x : unsigned(31 downto 0) := s;
    begin
        x := x xor shift_left(x, 13);
        x := x xor shift_right(x, 17);
        x := x xor shift_left(x, 5);
        return x;
    end function;

    function popcount(v : std_logic_vector) return integer is
        variable c : integer := 0;
    begin
        for i in v'range loop
            if v(i) = '1' then
                c := c + 1;
            end if;
        end loop;
        return c;
    end function;

begin
    clk <= not clk after 10 ns when not finished else '0';

    -- LFSR terpisah yang berjalan terus untuk S-Box DOM dan pembagian input menjadi share.
    u_prng_s : entity lib_sesudah.lfsr_prng
        generic map (OUT_W => 26, SEED => x"9E3779B97F4A7C15F39CC0605CEDC834")
        port map (clk => clk, rnd_out => rnd_sbox);
    u_prng_m : entity lib_sesudah.lfsr_prng
        generic map (OUT_W => 8, SEED => x"A5A5A5A55A5A5A5AC3C3C3C33C3C3C3C")
        port map (clk => clk, rnd_out => rnd_mask);

    -- Pipeline register S-Box baseline tanpa masking.
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                base_in_reg  <= (others => '0');
                base_out_reg <= (others => '0');
            elsif start_sb = '1' then
                base_in_reg  <= x_plain;
                base_out_reg <= aes_sbox(x_plain);
            end if;
        end if;
    end process;

    -- DOM S-Box dengan masking (mask_en=1).
    u_dom_masked : entity lib_sesudah.dom_sbox_ctrl
        port map (
            clk => clk, rst => rst, start => start_sb,
            x0 => x0_m, x1 => x1_m, rnd => rnd_sbox, rnd_valid => '1',
            ready => m_ready, done => m_done, y0 => m_y0, y1 => m_y1
        );

    -- S-Box DOM pembanding (mask_en=0 -> rnd=0, x0=0, x1=x).
    u_dom_unmasked : entity lib_sesudah.dom_sbox_ctrl
        port map (
            clk => clk, rst => rst, start => start_sb,
            x0 => x0_u, x1 => x1_u, rnd => ZERO26, rnd_valid => '1',
            ready => u_ready, done => u_done, y0 => u_y0, y1 => u_y1
        );

    stim : process
        file f_tvla : text open write_mode is "sca_sbox_tvla.csv";
        file f_cpa  : text open write_mode is "sca_sbox_cpa.csv";
        variable lbuf : line;

        -- Nama eksternal VHDL-2008 untuk mengamati register internal u_dom_masked.
        alias m_xr0     is << signal u_dom_masked.xr0 : mbyte_t >>;
        alias m_xr1     is << signal u_dom_masked.xr1 : mbyte_t >>;
        alias m_yr0     is << signal u_dom_masked.yr0 : mbyte_t >>;
        alias m_yr1     is << signal u_dom_masked.yr1 : mbyte_t >>;
        alias m_r0_0    is << signal u_dom_masked.u_sbox.r0_0 : mbyte_t >>;
        alias m_r0_1    is << signal u_dom_masked.u_sbox.r0_1 : mbyte_t >>;
        alias m_r1_ah0  is << signal u_dom_masked.u_sbox.r1_ah0 : gf16_t >>;
        alias m_r1_ah1  is << signal u_dom_masked.u_sbox.r1_ah1 : gf16_t >>;
        alias m_r1_al0  is << signal u_dom_masked.u_sbox.r1_al0 : gf16_t >>;
        alias m_r1_al1  is << signal u_dom_masked.u_sbox.r1_al1 : gf16_t >>;
        alias m_r2_in0  is << signal u_dom_masked.u_sbox.r2_in0 : gf16_t >>;
        alias m_r2_in1  is << signal u_dom_masked.u_sbox.r2_in1 : gf16_t >>;
        alias m_r2_cr0  is << signal u_dom_masked.u_sbox.r2_cr0 : gf16_t >>;
        alias m_r2_cr1  is << signal u_dom_masked.u_sbox.r2_cr1 : gf16_t >>;
        alias m_r2_ah0  is << signal u_dom_masked.u_sbox.r2_ah0 : gf16_t >>;
        alias m_r2_ah1  is << signal u_dom_masked.u_sbox.r2_ah1 : gf16_t >>;
        alias m_r2_al0  is << signal u_dom_masked.u_sbox.r2_al0 : gf16_t >>;
        alias m_r2_al1  is << signal u_dom_masked.u_sbox.r2_al1 : gf16_t >>;
        alias m_r3_dh0  is << signal u_dom_masked.u_sbox.r3_dh0 : gf4_t >>;
        alias m_r3_dh1  is << signal u_dom_masked.u_sbox.r3_dh1 : gf4_t >>;
        alias m_r3_dl0  is << signal u_dom_masked.u_sbox.r3_dl0 : gf4_t >>;
        alias m_r3_dl1  is << signal u_dom_masked.u_sbox.r3_dl1 : gf4_t >>;
        alias m_r3_ah0  is << signal u_dom_masked.u_sbox.r3_ah0 : gf16_t >>;
        alias m_r3_ah1  is << signal u_dom_masked.u_sbox.r3_ah1 : gf16_t >>;
        alias m_r3_al0  is << signal u_dom_masked.u_sbox.r3_al0 : gf16_t >>;
        alias m_r3_al1  is << signal u_dom_masked.u_sbox.r3_al1 : gf16_t >>;
        alias m_r4_in0  is << signal u_dom_masked.u_sbox.r4_in0 : gf4_t >>;
        alias m_r4_in1  is << signal u_dom_masked.u_sbox.r4_in1 : gf4_t >>;
        alias m_r4_cr0  is << signal u_dom_masked.u_sbox.r4_cr0 : gf4_t >>;
        alias m_r4_cr1  is << signal u_dom_masked.u_sbox.r4_cr1 : gf4_t >>;
        alias m_r4_dh0  is << signal u_dom_masked.u_sbox.r4_dh0 : gf4_t >>;
        alias m_r4_dh1  is << signal u_dom_masked.u_sbox.r4_dh1 : gf4_t >>;
        alias m_r4_dl0  is << signal u_dom_masked.u_sbox.r4_dl0 : gf4_t >>;
        alias m_r4_dl1  is << signal u_dom_masked.u_sbox.r4_dl1 : gf4_t >>;
        alias m_r4_ah0  is << signal u_dom_masked.u_sbox.r4_ah0 : gf16_t >>;
        alias m_r4_ah1  is << signal u_dom_masked.u_sbox.r4_ah1 : gf16_t >>;
        alias m_r4_al0  is << signal u_dom_masked.u_sbox.r4_al0 : gf16_t >>;
        alias m_r4_al1  is << signal u_dom_masked.u_sbox.r4_al1 : gf16_t >>;
        alias m_r5_D0   is << signal u_dom_masked.u_sbox.r5_D0  : gf4_t >>;
        alias m_r5_D1   is << signal u_dom_masked.u_sbox.r5_D1  : gf4_t >>;
        alias m_r5_dh0  is << signal u_dom_masked.u_sbox.r5_dh0 : gf4_t >>;
        alias m_r5_dh1  is << signal u_dom_masked.u_sbox.r5_dh1 : gf4_t >>;
        alias m_r5_dl0  is << signal u_dom_masked.u_sbox.r5_dl0 : gf4_t >>;
        alias m_r5_dl1  is << signal u_dom_masked.u_sbox.r5_dl1 : gf4_t >>;
        alias m_r5_ah0  is << signal u_dom_masked.u_sbox.r5_ah0 : gf16_t >>;
        alias m_r5_ah1  is << signal u_dom_masked.u_sbox.r5_ah1 : gf16_t >>;
        alias m_r5_al0  is << signal u_dom_masked.u_sbox.r5_al0 : gf16_t >>;
        alias m_r5_al1  is << signal u_dom_masked.u_sbox.r5_al1 : gf16_t >>;
        alias m_r6_ina0 is << signal u_dom_masked.u_sbox.r6_ina0 : gf4_t >>;
        alias m_r6_ina1 is << signal u_dom_masked.u_sbox.r6_ina1 : gf4_t >>;
        alias m_r6_cra0 is << signal u_dom_masked.u_sbox.r6_cra0 : gf4_t >>;
        alias m_r6_cra1 is << signal u_dom_masked.u_sbox.r6_cra1 : gf4_t >>;
        alias m_r6_inb0 is << signal u_dom_masked.u_sbox.r6_inb0 : gf4_t >>;
        alias m_r6_inb1 is << signal u_dom_masked.u_sbox.r6_inb1 : gf4_t >>;
        alias m_r6_crb0 is << signal u_dom_masked.u_sbox.r6_crb0 : gf4_t >>;
        alias m_r6_crb1 is << signal u_dom_masked.u_sbox.r6_crb1 : gf4_t >>;
        alias m_r6_ah0  is << signal u_dom_masked.u_sbox.r6_ah0 : gf16_t >>;
        alias m_r6_ah1  is << signal u_dom_masked.u_sbox.r6_ah1 : gf16_t >>;
        alias m_r6_al0  is << signal u_dom_masked.u_sbox.r6_al0 : gf16_t >>;
        alias m_r6_al1  is << signal u_dom_masked.u_sbox.r6_al1 : gf16_t >>;
        alias m_r7_ina0 is << signal u_dom_masked.u_sbox.r7_ina0 : gf16_t >>;
        alias m_r7_ina1 is << signal u_dom_masked.u_sbox.r7_ina1 : gf16_t >>;
        alias m_r7_cra0 is << signal u_dom_masked.u_sbox.r7_cra0 : gf16_t >>;
        alias m_r7_cra1 is << signal u_dom_masked.u_sbox.r7_cra1 : gf16_t >>;
        alias m_r7_inb0 is << signal u_dom_masked.u_sbox.r7_inb0 : gf16_t >>;
        alias m_r7_inb1 is << signal u_dom_masked.u_sbox.r7_inb1 : gf16_t >>;
        alias m_r7_crb0 is << signal u_dom_masked.u_sbox.r7_crb0 : gf16_t >>;
        alias m_r7_crb1 is << signal u_dom_masked.u_sbox.r7_crb1 : gf16_t >>;
        alias m_r8_0    is << signal u_dom_masked.u_sbox.r8_0 : mbyte_t >>;
        alias m_r8_1    is << signal u_dom_masked.u_sbox.r8_1 : mbyte_t >>;

        -- Nama eksternal VHDL-2008 untuk mengamati register internal u_dom_unmasked.
        alias u_xr0     is << signal u_dom_unmasked.xr0 : mbyte_t >>;
        alias u_xr1     is << signal u_dom_unmasked.xr1 : mbyte_t >>;
        alias u_yr0     is << signal u_dom_unmasked.yr0 : mbyte_t >>;
        alias u_yr1     is << signal u_dom_unmasked.yr1 : mbyte_t >>;
        alias u_r0_0    is << signal u_dom_unmasked.u_sbox.r0_0 : mbyte_t >>;
        alias u_r0_1    is << signal u_dom_unmasked.u_sbox.r0_1 : mbyte_t >>;
        alias u_r1_ah0  is << signal u_dom_unmasked.u_sbox.r1_ah0 : gf16_t >>;
        alias u_r1_ah1  is << signal u_dom_unmasked.u_sbox.r1_ah1 : gf16_t >>;
        alias u_r1_al0  is << signal u_dom_unmasked.u_sbox.r1_al0 : gf16_t >>;
        alias u_r1_al1  is << signal u_dom_unmasked.u_sbox.r1_al1 : gf16_t >>;
        alias u_r2_in0  is << signal u_dom_unmasked.u_sbox.r2_in0 : gf16_t >>;
        alias u_r2_in1  is << signal u_dom_unmasked.u_sbox.r2_in1 : gf16_t >>;
        alias u_r2_cr0  is << signal u_dom_unmasked.u_sbox.r2_cr0 : gf16_t >>;
        alias u_r2_cr1  is << signal u_dom_unmasked.u_sbox.r2_cr1 : gf16_t >>;
        alias u_r2_ah0  is << signal u_dom_unmasked.u_sbox.r2_ah0 : gf16_t >>;
        alias u_r2_ah1  is << signal u_dom_unmasked.u_sbox.r2_ah1 : gf16_t >>;
        alias u_r2_al0  is << signal u_dom_unmasked.u_sbox.r2_al0 : gf16_t >>;
        alias u_r2_al1  is << signal u_dom_unmasked.u_sbox.r2_al1 : gf16_t >>;
        alias u_r3_dh0  is << signal u_dom_unmasked.u_sbox.r3_dh0 : gf4_t >>;
        alias u_r3_dh1  is << signal u_dom_unmasked.u_sbox.r3_dh1 : gf4_t >>;
        alias u_r3_dl0  is << signal u_dom_unmasked.u_sbox.r3_dl0 : gf4_t >>;
        alias u_r3_dl1  is << signal u_dom_unmasked.u_sbox.r3_dl1 : gf4_t >>;
        alias u_r3_ah0  is << signal u_dom_unmasked.u_sbox.r3_ah0 : gf16_t >>;
        alias u_r3_ah1  is << signal u_dom_unmasked.u_sbox.r3_ah1 : gf16_t >>;
        alias u_r3_al0  is << signal u_dom_unmasked.u_sbox.r3_al0 : gf16_t >>;
        alias u_r3_al1  is << signal u_dom_unmasked.u_sbox.r3_al1 : gf16_t >>;
        alias u_r4_in0  is << signal u_dom_unmasked.u_sbox.r4_in0 : gf4_t >>;
        alias u_r4_in1  is << signal u_dom_unmasked.u_sbox.r4_in1 : gf4_t >>;
        alias u_r4_cr0  is << signal u_dom_unmasked.u_sbox.r4_cr0 : gf4_t >>;
        alias u_r4_cr1  is << signal u_dom_unmasked.u_sbox.r4_cr1 : gf4_t >>;
        alias u_r4_dh0  is << signal u_dom_unmasked.u_sbox.r4_dh0 : gf4_t >>;
        alias u_r4_dh1  is << signal u_dom_unmasked.u_sbox.r4_dh1 : gf4_t >>;
        alias u_r4_dl0  is << signal u_dom_unmasked.u_sbox.r4_dl0 : gf4_t >>;
        alias u_r4_dl1  is << signal u_dom_unmasked.u_sbox.r4_dl1 : gf4_t >>;
        alias u_r4_ah0  is << signal u_dom_unmasked.u_sbox.r4_ah0 : gf16_t >>;
        alias u_r4_ah1  is << signal u_dom_unmasked.u_sbox.r4_ah1 : gf16_t >>;
        alias u_r4_al0  is << signal u_dom_unmasked.u_sbox.r4_al0 : gf16_t >>;
        alias u_r4_al1  is << signal u_dom_unmasked.u_sbox.r4_al1 : gf16_t >>;
        alias u_r5_D0   is << signal u_dom_unmasked.u_sbox.r5_D0  : gf4_t >>;
        alias u_r5_D1   is << signal u_dom_unmasked.u_sbox.r5_D1  : gf4_t >>;
        alias u_r5_dh0  is << signal u_dom_unmasked.u_sbox.r5_dh0 : gf4_t >>;
        alias u_r5_dh1  is << signal u_dom_unmasked.u_sbox.r5_dh1 : gf4_t >>;
        alias u_r5_dl0  is << signal u_dom_unmasked.u_sbox.r5_dl0 : gf4_t >>;
        alias u_r5_dl1  is << signal u_dom_unmasked.u_sbox.r5_dl1 : gf4_t >>;
        alias u_r5_ah0  is << signal u_dom_unmasked.u_sbox.r5_ah0 : gf16_t >>;
        alias u_r5_ah1  is << signal u_dom_unmasked.u_sbox.r5_ah1 : gf16_t >>;
        alias u_r5_al0  is << signal u_dom_unmasked.u_sbox.r5_al0 : gf16_t >>;
        alias u_r5_al1  is << signal u_dom_unmasked.u_sbox.r5_al1 : gf16_t >>;
        alias u_r6_ina0 is << signal u_dom_unmasked.u_sbox.r6_ina0 : gf4_t >>;
        alias u_r6_ina1 is << signal u_dom_unmasked.u_sbox.r6_ina1 : gf4_t >>;
        alias u_r6_cra0 is << signal u_dom_unmasked.u_sbox.r6_cra0 : gf4_t >>;
        alias u_r6_cra1 is << signal u_dom_unmasked.u_sbox.r6_cra1 : gf4_t >>;
        alias u_r6_inb0 is << signal u_dom_unmasked.u_sbox.r6_inb0 : gf4_t >>;
        alias u_r6_inb1 is << signal u_dom_unmasked.u_sbox.r6_inb1 : gf4_t >>;
        alias u_r6_crb0 is << signal u_dom_unmasked.u_sbox.r6_crb0 : gf4_t >>;
        alias u_r6_crb1 is << signal u_dom_unmasked.u_sbox.r6_crb1 : gf4_t >>;
        alias u_r6_ah0  is << signal u_dom_unmasked.u_sbox.r6_ah0 : gf16_t >>;
        alias u_r6_ah1  is << signal u_dom_unmasked.u_sbox.r6_ah1 : gf16_t >>;
        alias u_r6_al0  is << signal u_dom_unmasked.u_sbox.r6_al0 : gf16_t >>;
        alias u_r6_al1  is << signal u_dom_unmasked.u_sbox.r6_al1 : gf16_t >>;
        alias u_r7_ina0 is << signal u_dom_unmasked.u_sbox.r7_ina0 : gf16_t >>;
        alias u_r7_ina1 is << signal u_dom_unmasked.u_sbox.r7_ina1 : gf16_t >>;
        alias u_r7_cra0 is << signal u_dom_unmasked.u_sbox.r7_cra0 : gf16_t >>;
        alias u_r7_cra1 is << signal u_dom_unmasked.u_sbox.r7_cra1 : gf16_t >>;
        alias u_r7_inb0 is << signal u_dom_unmasked.u_sbox.r7_inb0 : gf16_t >>;
        alias u_r7_inb1 is << signal u_dom_unmasked.u_sbox.r7_inb1 : gf16_t >>;
        alias u_r7_crb0 is << signal u_dom_unmasked.u_sbox.r7_crb0 : gf16_t >>;
        alias u_r7_crb1 is << signal u_dom_unmasked.u_sbox.r7_crb1 : gf16_t >>;
        alias u_r8_0    is << signal u_dom_unmasked.u_sbox.r8_0 : mbyte_t >>;
        alias u_r8_1    is << signal u_dom_unmasked.u_sbox.r8_1 : mbyte_t >>;

        variable rng : unsigned(31 downto 0) := x"13579BDF";
        variable grp : integer;
        variable x_val, d_val, m_val : std_logic_vector(7 downto 0);
        variable base_now, base_prev : std_logic_vector(15 downto 0) := (others => '0');
        variable m_now, m_prev       : std_logic_vector(259 downto 0) := (others => '0');
        variable u_now, u_prev       : std_logic_vector(259 downto 0) := (others => '0');

        type int_arr_t is array (0 to N_CYCLES-1) of integer;
        variable b_hd, b_hw, m_hd, m_hw, u_hd, u_hw : int_arr_t;

        impure function snap_masked return std_logic_vector is
        begin
            return m_xr0 & m_xr1 & m_yr0 & m_yr1 &
                   m_r0_0 & m_r0_1 &
                   m_r1_ah0 & m_r1_ah1 & m_r1_al0 & m_r1_al1 &
                   m_r2_in0 & m_r2_in1 & m_r2_cr0 & m_r2_cr1 & m_r2_ah0 & m_r2_ah1 & m_r2_al0 & m_r2_al1 &
                   m_r3_dh0 & m_r3_dh1 & m_r3_dl0 & m_r3_dl1 & m_r3_ah0 & m_r3_ah1 & m_r3_al0 & m_r3_al1 &
                   m_r4_in0 & m_r4_in1 & m_r4_cr0 & m_r4_cr1 & m_r4_dh0 & m_r4_dh1 & m_r4_dl0 & m_r4_dl1 &
                   m_r4_ah0 & m_r4_ah1 & m_r4_al0 & m_r4_al1 &
                   m_r5_D0  & m_r5_D1  & m_r5_dh0 & m_r5_dh1 & m_r5_dl0 & m_r5_dl1 &
                   m_r5_ah0 & m_r5_ah1 & m_r5_al0 & m_r5_al1 &
                   m_r6_ina0 & m_r6_ina1 & m_r6_cra0 & m_r6_cra1 & m_r6_inb0 & m_r6_inb1 & m_r6_crb0 & m_r6_crb1 &
                   m_r6_ah0 & m_r6_ah1 & m_r6_al0 & m_r6_al1 &
                   m_r7_ina0 & m_r7_ina1 & m_r7_cra0 & m_r7_cra1 & m_r7_inb0 & m_r7_inb1 & m_r7_crb0 & m_r7_crb1 &
                   m_r8_0 & m_r8_1;
        end function;

        impure function snap_unmasked return std_logic_vector is
        begin
            return u_xr0 & u_xr1 & u_yr0 & u_yr1 &
                   u_r0_0 & u_r0_1 &
                   u_r1_ah0 & u_r1_ah1 & u_r1_al0 & u_r1_al1 &
                   u_r2_in0 & u_r2_in1 & u_r2_cr0 & u_r2_cr1 & u_r2_ah0 & u_r2_ah1 & u_r2_al0 & u_r2_al1 &
                   u_r3_dh0 & u_r3_dh1 & u_r3_dl0 & u_r3_dl1 & u_r3_ah0 & u_r3_ah1 & u_r3_al0 & u_r3_al1 &
                   u_r4_in0 & u_r4_in1 & u_r4_cr0 & u_r4_cr1 & u_r4_dh0 & u_r4_dh1 & u_r4_dl0 & u_r4_dl1 &
                   u_r4_ah0 & u_r4_ah1 & u_r4_al0 & u_r4_al1 &
                   u_r5_D0  & u_r5_D1  & u_r5_dh0 & u_r5_dh1 & u_r5_dl0 & u_r5_dl1 &
                   u_r5_ah0 & u_r5_ah1 & u_r5_al0 & u_r5_al1 &
                   u_r6_ina0 & u_r6_ina1 & u_r6_cra0 & u_r6_cra1 & u_r6_inb0 & u_r6_inb1 & u_r6_crb0 & u_r6_crb1 &
                   u_r6_ah0 & u_r6_ah1 & u_r6_al0 & u_r6_al1 &
                   u_r7_ina0 & u_r7_ina1 & u_r7_cra0 & u_r7_cra1 & u_r7_inb0 & u_r7_inb1 & u_r7_crb0 & u_r7_crb1 &
                   u_r8_0 & u_r8_1;
        end function;

        procedure write_header(file f : text; tag_col : string) is
        begin
            write(lbuf, string'("trace,") & tag_col & string'(",x_in"));
            for c in 0 to N_CYCLES-1 loop
                write(lbuf, string'(",b_hd_") & integer'image(c));
            end loop;
            for c in 0 to N_CYCLES-1 loop
                write(lbuf, string'(",b_hw_") & integer'image(c));
            end loop;
            for c in 0 to N_CYCLES-1 loop
                write(lbuf, string'(",m_hd_") & integer'image(c));
            end loop;
            for c in 0 to N_CYCLES-1 loop
                write(lbuf, string'(",m_hw_") & integer'image(c));
            end loop;
            for c in 0 to N_CYCLES-1 loop
                write(lbuf, string'(",u_hd_") & integer'image(c));
            end loop;
            for c in 0 to N_CYCLES-1 loop
                write(lbuf, string'(",u_hw_") & integer'image(c));
            end loop;
            writeline(f, lbuf);
        end procedure;

        procedure run_one_trace(x_in_v : std_logic_vector(7 downto 0)) is
        begin
            -- Masukkan satu keadaan acak awal agar HD antarjejak tidak bias.
            wait until falling_edge(clk);
            m_val    := rnd_mask;
            x_plain  <= x_in_v;
            x0_m     <= m_val;
            x1_m     <= x_in_v xor m_val;
            x0_u     <= x"00";
            x1_u     <= x_in_v;
            start_sb <= '1';

            base_prev := base_in_reg & base_out_reg;
            m_prev    := snap_masked;
            u_prev    := snap_unmasked;

            for c in 0 to N_CYCLES-1 loop
                wait until rising_edge(clk);
                wait for 1 ns;
                if c = 0 then
                    start_sb <= '0';
                end if;
                base_now := base_in_reg & base_out_reg;
                m_now    := snap_masked;
                u_now    := snap_unmasked;

                b_hd(c) := popcount(base_now xor base_prev);
                b_hw(c) := popcount(base_now);
                m_hd(c) := popcount(m_now xor m_prev);
                m_hw(c) := popcount(m_now);
                u_hd(c) := popcount(u_now xor u_prev);
                u_hw(c) := popcount(u_now);

                base_prev := base_now;
                m_prev    := m_now;
                u_prev    := u_now;
            end loop;

            -- Periksa kebenaran fungsi pada setiap trace.
            assert (m_y0 xor m_y1) = aes_sbox(x_in_v)
                report "SCA SBOX ERROR: DOM masked mismatch" severity failure;
            assert (u_y0 xor u_y1) = aes_sbox(x_in_v)
                report "SCA SBOX ERROR: DOM unmasked mismatch" severity failure;
            assert base_out_reg = aes_sbox(x_in_v)
                report "SCA SBOX ERROR: baseline mismatch" severity failure;
        end procedure;

        procedure dump_row(file f : text; idx : integer; tag_val : integer; x_v : std_logic_vector(7 downto 0)) is
        begin
            write(lbuf, integer'image(idx) & "," & integer'image(tag_val) & "," & integer'image(to_integer(unsigned(x_v))));
            for c in 0 to N_CYCLES-1 loop write(lbuf, "," & integer'image(b_hd(c))); end loop;
            for c in 0 to N_CYCLES-1 loop write(lbuf, "," & integer'image(b_hw(c))); end loop;
            for c in 0 to N_CYCLES-1 loop write(lbuf, "," & integer'image(m_hd(c))); end loop;
            for c in 0 to N_CYCLES-1 loop write(lbuf, "," & integer'image(m_hw(c))); end loop;
            for c in 0 to N_CYCLES-1 loop write(lbuf, "," & integer'image(u_hd(c))); end loop;
            for c in 0 to N_CYCLES-1 loop write(lbuf, "," & integer'image(u_hw(c))); end loop;
            writeline(f, lbuf);
        end procedure;

    begin
        wait for 45 ns;
        wait until falling_edge(clk);
        rst <= '0';

        -- Jalankan 10 siklus clock awal untuk menginisialisasi LFSR dan register.
        for w in 0 to 9 loop
            wait until rising_edge(clk);
        end loop;

        -- ===== 1. DATA TVLA (x tetap 0x53 dan x acak, pemilihan acak ISO/NIST) =====
        write_header(f_tvla, "group");
        for i in 0 to N_TVLA-1 loop
            rng := xorshift32(rng);
            if rng(16) = '0' then
                grp   := 0;
                x_val := FIXED_X;
            else
                grp   := 1;
                x_val := std_logic_vector(rng(7 downto 0));
            end if;
            run_one_trace(x_val);
            dump_row(f_tvla, i, grp, x_val);
        end loop;
        report "PASS: SCA S-Box TVLA dataset generated (2000 traces)" severity note;

        -- ===== 2. DATA CPA (x = d xor K_SECRET, K_SECRET = 0x2B) =====
        write_header(f_cpa, "d_known");
        for i in 0 to N_CPA-1 loop
            rng := xorshift32(rng);
            d_val := std_logic_vector(rng(7 downto 0));
            x_val := d_val xor K_SECRET;
            run_one_trace(x_val);
            dump_row(f_cpa, i, to_integer(unsigned(d_val)), x_val);
        end loop;
        report "PASS: SCA S-Box CPA dataset generated (2000 traces)" severity note;

        finished <= true;
        wait;
    end process;
end architecture sim;
