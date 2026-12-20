-- Testbench VHDL-2008 untuk trace side-channel tanpa mengubah core key expansion lengkap.
-- Bandingkan aktivitas switching register RTL (HD dan HW) pada 1000 trace,
-- 500 kunci NIST tetap dan 500 kunci acak 128 bit yang diselingi, untuk:
--   1. lib_sebelum.aes128_keyexp (baseline tanpa masking, 22 siklus clock: K0..K10)
--   2. lib_sesudah.aes128_keyexp_ws dengan mask_en=1 (DOM dengan masking, round 1 = 66 siklus clock)
--      Catat datapath internal dengan masking (580 flip-flop) dan core lengkap termasuk batas out_key.
--   3. lib_sesudah.aes128_keyexp_ws dengan mask_en=0 (pembanding tanpa masking, round 1 = 66 siklus clock)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

library lib_sebelum;
library lib_sesudah;
use lib_sesudah.aes_masked_pkg.all;

entity tb_sca_keyexp is
end entity tb_sca_keyexp;

architecture sim of tb_sca_keyexp is
    constant N_TRACES   : integer := 1000;
    constant CYC_BASE   : integer := 22;
    constant CYC_MASKED : integer := 66; -- K0 sampai round pertama penuh (4 operasi S-Box DOM + K1).
    constant NIST_KEY   : std_logic_vector(127 downto 0) := x"2B7E151628AED2A6ABF7158809CF4F3C";

    signal clk      : std_logic := '0';
    signal rst      : std_logic := '1';
    signal start_ke : std_logic := '0';
    signal key_in   : std_logic_vector(127 downto 0) := (others => '0');
    signal finished : boolean := false;

    -- Output baseline.
    signal b_rkey : std_logic_vector(127 downto 0);
    signal b_ridx : std_logic_vector(3 downto 0);
    signal b_val, b_done, b_busy : std_logic;

    -- Output dengan masking (mask_en=1).
    signal m_rkey, m_s0, m_s1 : std_logic_vector(127 downto 0);
    signal m_ridx : std_logic_vector(3 downto 0);
    signal m_val, m_done, m_busy : std_logic;

    -- Output pembanding tanpa masking (mask_en=0).
    signal u_rkey, u_s0, u_s1 : std_logic_vector(127 downto 0);
    signal u_ridx : std_logic_vector(3 downto 0);
    signal u_val, u_done, u_busy : std_logic;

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

    function to_hex32(v : std_logic_vector(127 downto 0)) return string is
        constant HEX : string(1 to 16) := "0123456789ABCDEF";
        variable res : string(1 to 32);
        variable nib : integer;
    begin
        for i in 0 to 31 loop
            nib := to_integer(unsigned(v(127 - 4*i downto 124 - 4*i)));
            res(i + 1) := HEX(nib + 1);
        end loop;
        return res;
    end function;
begin
    clk <= not clk after 10 ns when not finished else '0';

    u_base : entity lib_sebelum.aes128_keyexp
        port map (
            clk => clk, rst => rst, start => start_ke, key_in => key_in,
            round_key => b_rkey, round_index => b_ridx,
            valid => b_val, done => b_done, busy => b_busy
        );

    u_masked : entity lib_sesudah.aes128_keyexp_ws
        port map (
            clk => clk, rst => rst, start => start_ke, mask_en => '1', key_in => key_in,
            round_key => m_rkey, round_index => m_ridx,
            valid => m_val, done => m_done, busy => m_busy,
            share0_out => m_s0, share1_out => m_s1
        );

    u_ctrl : entity lib_sesudah.aes128_keyexp_ws
        port map (
            clk => clk, rst => rst, start => start_ke, mask_en => '0', key_in => key_in,
            round_key => u_rkey, round_index => u_ridx,
            valid => u_val, done => u_done, busy => u_busy,
            share0_out => u_s0, share1_out => u_s1
        );

    stim : process
        file f_base   : text open write_mode is "sca_ke_sebelum.csv";
        file f_masked : text open write_mode is "sca_ke_sesudah_masked.csv";
        file f_ctrl   : text open write_mode is "sca_ke_sesudah_ctrl.csv";
        variable lbuf : line;

        -- Register internal baseline (288 bit).
        alias b_key_reg  is << signal u_base.key_reg  : std_logic_vector(127 downto 0) >>;
        alias b_sbox_reg is << signal u_base.sbox_reg : std_logic_vector(31 downto 0) >>;
        alias b_out_key  is << signal u_base.out_key  : std_logic_vector(127 downto 0) >>;

        -- Register internal dengan masking (mask_en=1): 580 bit dengan masking + 128 bit pada batas out_key.
        alias m_win_a   is << signal u_masked.win_a   : key128_t >>;
        alias m_win_b   is << signal u_masked.win_b   : key128_t >>;
        alias m_tw_a    is << signal u_masked.tw_a    : mword_t >>;
        alias m_tw_b    is << signal u_masked.tw_b    : mword_t >>;
        alias m_out_key is << signal u_masked.out_key : key128_t >>;
        alias m_xr0     is << signal u_masked.u_sbox.xr0 : mbyte_t >>;
        alias m_xr1     is << signal u_masked.u_sbox.xr1 : mbyte_t >>;
        alias m_yr0     is << signal u_masked.u_sbox.yr0 : mbyte_t >>;
        alias m_yr1     is << signal u_masked.u_sbox.yr1 : mbyte_t >>;
        alias m_r0_0    is << signal u_masked.u_sbox.u_sbox.r0_0 : mbyte_t >>;
        alias m_r0_1    is << signal u_masked.u_sbox.u_sbox.r0_1 : mbyte_t >>;
        alias m_r1_ah0  is << signal u_masked.u_sbox.u_sbox.r1_ah0 : gf16_t >>;
        alias m_r1_ah1  is << signal u_masked.u_sbox.u_sbox.r1_ah1 : gf16_t >>;
        alias m_r1_al0  is << signal u_masked.u_sbox.u_sbox.r1_al0 : gf16_t >>;
        alias m_r1_al1  is << signal u_masked.u_sbox.u_sbox.r1_al1 : gf16_t >>;
        alias m_r2_in0  is << signal u_masked.u_sbox.u_sbox.r2_in0 : gf16_t >>;
        alias m_r2_in1  is << signal u_masked.u_sbox.u_sbox.r2_in1 : gf16_t >>;
        alias m_r2_cr0  is << signal u_masked.u_sbox.u_sbox.r2_cr0 : gf16_t >>;
        alias m_r2_cr1  is << signal u_masked.u_sbox.u_sbox.r2_cr1 : gf16_t >>;
        alias m_r2_ah0  is << signal u_masked.u_sbox.u_sbox.r2_ah0 : gf16_t >>;
        alias m_r2_ah1  is << signal u_masked.u_sbox.u_sbox.r2_ah1 : gf16_t >>;
        alias m_r2_al0  is << signal u_masked.u_sbox.u_sbox.r2_al0 : gf16_t >>;
        alias m_r2_al1  is << signal u_masked.u_sbox.u_sbox.r2_al1 : gf16_t >>;
        alias m_r3_dh0  is << signal u_masked.u_sbox.u_sbox.r3_dh0 : gf4_t >>;
        alias m_r3_dh1  is << signal u_masked.u_sbox.u_sbox.r3_dh1 : gf4_t >>;
        alias m_r3_dl0  is << signal u_masked.u_sbox.u_sbox.r3_dl0 : gf4_t >>;
        alias m_r3_dl1  is << signal u_masked.u_sbox.u_sbox.r3_dl1 : gf4_t >>;
        alias m_r3_ah0  is << signal u_masked.u_sbox.u_sbox.r3_ah0 : gf16_t >>;
        alias m_r3_ah1  is << signal u_masked.u_sbox.u_sbox.r3_ah1 : gf16_t >>;
        alias m_r3_al0  is << signal u_masked.u_sbox.u_sbox.r3_al0 : gf16_t >>;
        alias m_r3_al1  is << signal u_masked.u_sbox.u_sbox.r3_al1 : gf16_t >>;
        alias m_r4_in0  is << signal u_masked.u_sbox.u_sbox.r4_in0 : gf4_t >>;
        alias m_r4_in1  is << signal u_masked.u_sbox.u_sbox.r4_in1 : gf4_t >>;
        alias m_r4_cr0  is << signal u_masked.u_sbox.u_sbox.r4_cr0 : gf4_t >>;
        alias m_r4_cr1  is << signal u_masked.u_sbox.u_sbox.r4_cr1 : gf4_t >>;
        alias m_r4_dh0  is << signal u_masked.u_sbox.u_sbox.r4_dh0 : gf4_t >>;
        alias m_r4_dh1  is << signal u_masked.u_sbox.u_sbox.r4_dh1 : gf4_t >>;
        alias m_r4_dl0  is << signal u_masked.u_sbox.u_sbox.r4_dl0 : gf4_t >>;
        alias m_r4_dl1  is << signal u_masked.u_sbox.u_sbox.r4_dl1 : gf4_t >>;
        alias m_r4_ah0  is << signal u_masked.u_sbox.u_sbox.r4_ah0 : gf16_t >>;
        alias m_r4_ah1  is << signal u_masked.u_sbox.u_sbox.r4_ah1 : gf16_t >>;
        alias m_r4_al0  is << signal u_masked.u_sbox.u_sbox.r4_al0 : gf16_t >>;
        alias m_r4_al1  is << signal u_masked.u_sbox.u_sbox.r4_al1 : gf16_t >>;
        alias m_r5_D0   is << signal u_masked.u_sbox.u_sbox.r5_D0  : gf4_t >>;
        alias m_r5_D1   is << signal u_masked.u_sbox.u_sbox.r5_D1  : gf4_t >>;
        alias m_r5_dh0  is << signal u_masked.u_sbox.u_sbox.r5_dh0 : gf4_t >>;
        alias m_r5_dh1  is << signal u_masked.u_sbox.u_sbox.r5_dh1 : gf4_t >>;
        alias m_r5_dl0  is << signal u_masked.u_sbox.u_sbox.r5_dl0 : gf4_t >>;
        alias m_r5_dl1  is << signal u_masked.u_sbox.u_sbox.r5_dl1 : gf4_t >>;
        alias m_r5_ah0  is << signal u_masked.u_sbox.u_sbox.r5_ah0 : gf16_t >>;
        alias m_r5_ah1  is << signal u_masked.u_sbox.u_sbox.r5_ah1 : gf16_t >>;
        alias m_r5_al0  is << signal u_masked.u_sbox.u_sbox.r5_al0 : gf16_t >>;
        alias m_r5_al1  is << signal u_masked.u_sbox.u_sbox.r5_al1 : gf16_t >>;
        alias m_r6_ina0 is << signal u_masked.u_sbox.u_sbox.r6_ina0 : gf4_t >>;
        alias m_r6_ina1 is << signal u_masked.u_sbox.u_sbox.r6_ina1 : gf4_t >>;
        alias m_r6_cra0 is << signal u_masked.u_sbox.u_sbox.r6_cra0 : gf4_t >>;
        alias m_r6_cra1 is << signal u_masked.u_sbox.u_sbox.r6_cra1 : gf4_t >>;
        alias m_r6_inb0 is << signal u_masked.u_sbox.u_sbox.r6_inb0 : gf4_t >>;
        alias m_r6_inb1 is << signal u_masked.u_sbox.u_sbox.r6_inb1 : gf4_t >>;
        alias m_r6_crb0 is << signal u_masked.u_sbox.u_sbox.r6_crb0 : gf4_t >>;
        alias m_r6_crb1 is << signal u_masked.u_sbox.u_sbox.r6_crb1 : gf4_t >>;
        alias m_r6_ah0  is << signal u_masked.u_sbox.u_sbox.r6_ah0 : gf16_t >>;
        alias m_r6_ah1  is << signal u_masked.u_sbox.u_sbox.r6_ah1 : gf16_t >>;
        alias m_r6_al0  is << signal u_masked.u_sbox.u_sbox.r6_al0 : gf16_t >>;
        alias m_r6_al1  is << signal u_masked.u_sbox.u_sbox.r6_al1 : gf16_t >>;
        alias m_r7_ina0 is << signal u_masked.u_sbox.u_sbox.r7_ina0 : gf16_t >>;
        alias m_r7_ina1 is << signal u_masked.u_sbox.u_sbox.r7_ina1 : gf16_t >>;
        alias m_r7_cra0 is << signal u_masked.u_sbox.u_sbox.r7_cra0 : gf16_t >>;
        alias m_r7_cra1 is << signal u_masked.u_sbox.u_sbox.r7_cra1 : gf16_t >>;
        alias m_r7_inb0 is << signal u_masked.u_sbox.u_sbox.r7_inb0 : gf16_t >>;
        alias m_r7_inb1 is << signal u_masked.u_sbox.u_sbox.r7_inb1 : gf16_t >>;
        alias m_r7_crb0 is << signal u_masked.u_sbox.u_sbox.r7_crb0 : gf16_t >>;
        alias m_r7_crb1 is << signal u_masked.u_sbox.u_sbox.r7_crb1 : gf16_t >>;
        alias m_r8_0    is << signal u_masked.u_sbox.u_sbox.r8_0 : mbyte_t >>;
        alias m_r8_1    is << signal u_masked.u_sbox.u_sbox.r8_1 : mbyte_t >>;

        -- Register internal pembanding (mask_en=0).
        alias u_win_a   is << signal u_ctrl.win_a   : key128_t >>;
        alias u_win_b   is << signal u_ctrl.win_b   : key128_t >>;
        alias u_tw_a    is << signal u_ctrl.tw_a    : mword_t >>;
        alias u_tw_b    is << signal u_ctrl.tw_b    : mword_t >>;
        alias u_out_key is << signal u_ctrl.out_key : key128_t >>;
        alias u_xr0     is << signal u_ctrl.u_sbox.xr0 : mbyte_t >>;
        alias u_xr1     is << signal u_ctrl.u_sbox.xr1 : mbyte_t >>;
        alias u_yr0     is << signal u_ctrl.u_sbox.yr0 : mbyte_t >>;
        alias u_yr1     is << signal u_ctrl.u_sbox.yr1 : mbyte_t >>;
        alias u_r0_0    is << signal u_ctrl.u_sbox.u_sbox.r0_0 : mbyte_t >>;
        alias u_r0_1    is << signal u_ctrl.u_sbox.u_sbox.r0_1 : mbyte_t >>;
        alias u_r1_ah0  is << signal u_ctrl.u_sbox.u_sbox.r1_ah0 : gf16_t >>;
        alias u_r1_ah1  is << signal u_ctrl.u_sbox.u_sbox.r1_ah1 : gf16_t >>;
        alias u_r1_al0  is << signal u_ctrl.u_sbox.u_sbox.r1_al0 : gf16_t >>;
        alias u_r1_al1  is << signal u_ctrl.u_sbox.u_sbox.r1_al1 : gf16_t >>;
        alias u_r2_in0  is << signal u_ctrl.u_sbox.u_sbox.r2_in0 : gf16_t >>;
        alias u_r2_in1  is << signal u_ctrl.u_sbox.u_sbox.r2_in1 : gf16_t >>;
        alias u_r2_cr0  is << signal u_ctrl.u_sbox.u_sbox.r2_cr0 : gf16_t >>;
        alias u_r2_cr1  is << signal u_ctrl.u_sbox.u_sbox.r2_cr1 : gf16_t >>;
        alias u_r2_ah0  is << signal u_ctrl.u_sbox.u_sbox.r2_ah0 : gf16_t >>;
        alias u_r2_ah1  is << signal u_ctrl.u_sbox.u_sbox.r2_ah1 : gf16_t >>;
        alias u_r2_al0  is << signal u_ctrl.u_sbox.u_sbox.r2_al0 : gf16_t >>;
        alias u_r2_al1  is << signal u_ctrl.u_sbox.u_sbox.r2_al1 : gf16_t >>;
        alias u_r3_dh0  is << signal u_ctrl.u_sbox.u_sbox.r3_dh0 : gf4_t >>;
        alias u_r3_dh1  is << signal u_ctrl.u_sbox.u_sbox.r3_dh1 : gf4_t >>;
        alias u_r3_dl0  is << signal u_ctrl.u_sbox.u_sbox.r3_dl0 : gf4_t >>;
        alias u_r3_dl1  is << signal u_ctrl.u_sbox.u_sbox.r3_dl1 : gf4_t >>;
        alias u_r3_ah0  is << signal u_ctrl.u_sbox.u_sbox.r3_ah0 : gf16_t >>;
        alias u_r3_ah1  is << signal u_ctrl.u_sbox.u_sbox.r3_ah1 : gf16_t >>;
        alias u_r3_al0  is << signal u_ctrl.u_sbox.u_sbox.r3_al0 : gf16_t >>;
        alias u_r3_al1  is << signal u_ctrl.u_sbox.u_sbox.r3_al1 : gf16_t >>;
        alias u_r4_in0  is << signal u_ctrl.u_sbox.u_sbox.r4_in0 : gf4_t >>;
        alias u_r4_in1  is << signal u_ctrl.u_sbox.u_sbox.r4_in1 : gf4_t >>;
        alias u_r4_cr0  is << signal u_ctrl.u_sbox.u_sbox.r4_cr0 : gf4_t >>;
        alias u_r4_cr1  is << signal u_ctrl.u_sbox.u_sbox.r4_cr1 : gf4_t >>;
        alias u_r4_dh0  is << signal u_ctrl.u_sbox.u_sbox.r4_dh0 : gf4_t >>;
        alias u_r4_dh1  is << signal u_ctrl.u_sbox.u_sbox.r4_dh1 : gf4_t >>;
        alias u_r4_dl0  is << signal u_ctrl.u_sbox.u_sbox.r4_dl0 : gf4_t >>;
        alias u_r4_dl1  is << signal u_ctrl.u_sbox.u_sbox.r4_dl1 : gf4_t >>;
        alias u_r4_ah0  is << signal u_ctrl.u_sbox.u_sbox.r4_ah0 : gf16_t >>;
        alias u_r4_ah1  is << signal u_ctrl.u_sbox.u_sbox.r4_ah1 : gf16_t >>;
        alias u_r4_al0  is << signal u_ctrl.u_sbox.u_sbox.r4_al0 : gf16_t >>;
        alias u_r4_al1  is << signal u_ctrl.u_sbox.u_sbox.r4_al1 : gf16_t >>;
        alias u_r5_D0   is << signal u_ctrl.u_sbox.u_sbox.r5_D0  : gf4_t >>;
        alias u_r5_D1   is << signal u_ctrl.u_sbox.u_sbox.r5_D1  : gf4_t >>;
        alias u_r5_dh0  is << signal u_ctrl.u_sbox.u_sbox.r5_dh0 : gf4_t >>;
        alias u_r5_dh1  is << signal u_ctrl.u_sbox.u_sbox.r5_dh1 : gf4_t >>;
        alias u_r5_dl0  is << signal u_ctrl.u_sbox.u_sbox.r5_dl0 : gf4_t >>;
        alias u_r5_dl1  is << signal u_ctrl.u_sbox.u_sbox.r5_dl1 : gf4_t >>;
        alias u_r5_ah0  is << signal u_ctrl.u_sbox.u_sbox.r5_ah0 : gf16_t >>;
        alias u_r5_ah1  is << signal u_ctrl.u_sbox.u_sbox.r5_ah1 : gf16_t >>;
        alias u_r5_al0  is << signal u_ctrl.u_sbox.u_sbox.r5_al0 : gf16_t >>;
        alias u_r5_al1  is << signal u_ctrl.u_sbox.u_sbox.r5_al1 : gf16_t >>;
        alias u_r6_ina0 is << signal u_ctrl.u_sbox.u_sbox.r6_ina0 : gf4_t >>;
        alias u_r6_ina1 is << signal u_ctrl.u_sbox.u_sbox.r6_ina1 : gf4_t >>;
        alias u_r6_cra0 is << signal u_ctrl.u_sbox.u_sbox.r6_cra0 : gf4_t >>;
        alias u_r6_cra1 is << signal u_ctrl.u_sbox.u_sbox.r6_cra1 : gf4_t >>;
        alias u_r6_inb0 is << signal u_ctrl.u_sbox.u_sbox.r6_inb0 : gf4_t >>;
        alias u_r6_inb1 is << signal u_ctrl.u_sbox.u_sbox.r6_inb1 : gf4_t >>;
        alias u_r6_crb0 is << signal u_ctrl.u_sbox.u_sbox.r6_crb0 : gf4_t >>;
        alias u_r6_crb1 is << signal u_ctrl.u_sbox.u_sbox.r6_crb1 : gf4_t >>;
        alias u_r6_ah0  is << signal u_ctrl.u_sbox.u_sbox.r6_ah0 : gf16_t >>;
        alias u_r6_ah1  is << signal u_ctrl.u_sbox.u_sbox.r6_ah1 : gf16_t >>;
        alias u_r6_al0  is << signal u_ctrl.u_sbox.u_sbox.r6_al0 : gf16_t >>;
        alias u_r6_al1  is << signal u_ctrl.u_sbox.u_sbox.r6_al1 : gf16_t >>;
        alias u_r7_ina0 is << signal u_ctrl.u_sbox.u_sbox.r7_ina0 : gf16_t >>;
        alias u_r7_ina1 is << signal u_ctrl.u_sbox.u_sbox.r7_ina1 : gf16_t >>;
        alias u_r7_cra0 is << signal u_ctrl.u_sbox.u_sbox.r7_cra0 : gf16_t >>;
        alias u_r7_cra1 is << signal u_ctrl.u_sbox.u_sbox.r7_cra1 : gf16_t >>;
        alias u_r7_inb0 is << signal u_ctrl.u_sbox.u_sbox.r7_inb0 : gf16_t >>;
        alias u_r7_inb1 is << signal u_ctrl.u_sbox.u_sbox.r7_inb1 : gf16_t >>;
        alias u_r7_crb0 is << signal u_ctrl.u_sbox.u_sbox.r7_crb0 : gf16_t >>;
        alias u_r7_crb1 is << signal u_ctrl.u_sbox.u_sbox.r7_crb1 : gf16_t >>;
        alias u_r8_0    is << signal u_ctrl.u_sbox.u_sbox.r8_0 : mbyte_t >>;
        alias u_r8_1    is << signal u_ctrl.u_sbox.u_sbox.r8_1 : mbyte_t >>;

        impure function snap_base return std_logic_vector is
        begin
            return b_key_reg & b_sbox_reg & b_out_key;
        end function;

        impure function snap_m_int return std_logic_vector is
        begin
            return m_win_a & m_win_b & m_tw_a & m_tw_b &
                   m_xr0 & m_xr1 & m_yr0 & m_yr1 &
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

        impure function snap_u_int return std_logic_vector is
        begin
            return u_win_a & u_win_b & u_tw_a & u_tw_b &
                   u_xr0 & u_xr1 & u_yr0 & u_yr1 &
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

        variable rng : unsigned(31 downto 0) := x"CAFEBABE";
        variable grp : integer;
        variable k_v : std_logic_vector(127 downto 0);
        variable b_now, b_prev : std_logic_vector(287 downto 0);
        variable mi_now, mi_prev, ui_now, ui_prev : std_logic_vector(579 downto 0);
        variable mo_now, mo_prev, uo_now, uo_prev : std_logic_vector(127 downto 0);

        type base_arr_t is array (0 to CYC_BASE-1) of integer;
        type mask_arr_t is array (0 to CYC_MASKED-1) of integer;
        variable b_hd, b_hw : base_arr_t;
        variable mi_hd, mi_hw, mf_hd, mf_hw : mask_arr_t;
        variable ui_hd, ui_hw, uf_hd, uf_hw : mask_arr_t;
    begin
        -- Tulis judul kolom CSV.
        write(lbuf, string'("trace,group,key_hex"));
        for c in 0 to CYC_BASE-1 loop write(lbuf, string'(",hd_") & integer'image(c)); end loop;
        for c in 0 to CYC_BASE-1 loop write(lbuf, string'(",hw_") & integer'image(c)); end loop;
        writeline(f_base, lbuf);

        write(lbuf, string'("trace,group,key_hex"));
        for c in 0 to CYC_MASKED-1 loop write(lbuf, string'(",hd_int_") & integer'image(c)); end loop;
        for c in 0 to CYC_MASKED-1 loop write(lbuf, string'(",hw_int_") & integer'image(c)); end loop;
        for c in 0 to CYC_MASKED-1 loop write(lbuf, string'(",hd_full_") & integer'image(c)); end loop;
        for c in 0 to CYC_MASKED-1 loop write(lbuf, string'(",hw_full_") & integer'image(c)); end loop;
        writeline(f_masked, lbuf);

        write(lbuf, string'("trace,group,key_hex"));
        for c in 0 to CYC_MASKED-1 loop write(lbuf, string'(",hd_int_") & integer'image(c)); end loop;
        for c in 0 to CYC_MASKED-1 loop write(lbuf, string'(",hw_int_") & integer'image(c)); end loop;
        for c in 0 to CYC_MASKED-1 loop write(lbuf, string'(",hd_full_") & integer'image(c)); end loop;
        for c in 0 to CYC_MASKED-1 loop write(lbuf, string'(",hw_full_") & integer'image(c)); end loop;
        writeline(f_ctrl, lbuf);

        wait for 45 ns;
        wait until falling_edge(clk);
        rst <= '0';

        for t in 0 to N_TRACES-1 loop
            grp := t mod 2;
            if grp = 0 then
                k_v := NIST_KEY;
            else
                for w in 0 to 3 loop
                    rng := xorshift32(rng);
                    k_v(127 - 32*w downto 96 - 32*w) := std_logic_vector(rng);
                end loop;
            end if;

            -- Aktifkan rst satu siklus clock agar FSM kembali ke IDLE; lfsr_prng tidak memiliki rst sehingga tetap berjalan.
            wait until falling_edge(clk);
            rst <= '1';
            wait until rising_edge(clk);
            wait until falling_edge(clk);
            rst <= '0';
            key_in <= k_v;
            start_ke <= '1';

            b_prev  := snap_base;
            mi_prev := snap_m_int;
            mo_prev := m_out_key;
            ui_prev := snap_u_int;
            uo_prev := u_out_key;

            for c in 0 to CYC_MASKED-1 loop
                wait until rising_edge(clk);
                wait for 1 ns;
                if c = 0 then
                    start_ke <= '0';
                end if;
                if c < CYC_BASE then
                    b_now := snap_base;
                    b_hd(c) := popcount(b_now xor b_prev);
                    b_hw(c) := popcount(b_now);
                    b_prev  := b_now;
                end if;
                mi_now := snap_m_int;
                mo_now := m_out_key;
                mi_hd(c) := popcount(mi_now xor mi_prev);
                mi_hw(c) := popcount(mi_now);
                mf_hd(c) := mi_hd(c) + popcount(mo_now xor mo_prev);
                mf_hw(c) := mi_hw(c) + popcount(mo_now);
                mi_prev  := mi_now;
                mo_prev  := mo_now;

                ui_now := snap_u_int;
                uo_now := u_out_key;
                ui_hd(c) := popcount(ui_now xor ui_prev);
                ui_hw(c) := popcount(ui_now);
                uf_hd(c) := ui_hd(c) + popcount(uo_now xor uo_prev);
                uf_hw(c) := ui_hw(c) + popcount(uo_now);
                ui_prev  := ui_now;
                uo_prev  := uo_now;
            end loop;

            -- Periksa kesetaraan fungsi pada K1 (siklus clock 64).
            assert m_rkey = u_rkey
                report "SCA KEYEXP ERROR: masked vs ctrl K1 mismatch at trace " & integer'image(t)
                severity failure;

            -- Tulis baris data.
            write(lbuf, integer'image(t) & "," & integer'image(grp) & "," & to_hex32(k_v));
            for c in 0 to CYC_BASE-1 loop write(lbuf, "," & integer'image(b_hd(c))); end loop;
            for c in 0 to CYC_BASE-1 loop write(lbuf, "," & integer'image(b_hw(c))); end loop;
            writeline(f_base, lbuf);

            write(lbuf, integer'image(t) & "," & integer'image(grp) & "," & to_hex32(k_v));
            for c in 0 to CYC_MASKED-1 loop write(lbuf, "," & integer'image(mi_hd(c))); end loop;
            for c in 0 to CYC_MASKED-1 loop write(lbuf, "," & integer'image(mi_hw(c))); end loop;
            for c in 0 to CYC_MASKED-1 loop write(lbuf, "," & integer'image(mf_hd(c))); end loop;
            for c in 0 to CYC_MASKED-1 loop write(lbuf, "," & integer'image(mf_hw(c))); end loop;
            writeline(f_masked, lbuf);

            write(lbuf, integer'image(t) & "," & integer'image(grp) & "," & to_hex32(k_v));
            for c in 0 to CYC_MASKED-1 loop write(lbuf, "," & integer'image(ui_hd(c))); end loop;
            for c in 0 to CYC_MASKED-1 loop write(lbuf, "," & integer'image(ui_hw(c))); end loop;
            for c in 0 to CYC_MASKED-1 loop write(lbuf, "," & integer'image(uf_hd(c))); end loop;
            for c in 0 to CYC_MASKED-1 loop write(lbuf, "," & integer'image(uf_hw(c))); end loop;
            writeline(f_ctrl, lbuf);
        end loop;

        report "PASS: SCA Key Expansion dataset generated (1000 traces x 3 cores)" severity note;
        finished <= true;
        wait;
    end process;
end architecture sim;
