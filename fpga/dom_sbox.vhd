-- =====================================================================
-- dom_sbox: S-Box AES 8 bit dengan Domain-Oriented Masking (DOM) orde pertama,
--            dua share Boolean, arsitektur composite-field (Canright) dengan pipeline.
--
-- Fungsi				  : (y0 xor y1) = SBOX(x0 xor x1)
-- Latensi: 9 siklus clock (in_valid -> out_valid), throughput 1 byte per siklus clock.
-- Randomness: 26 bit pseudorandom baru per siklus clock (rnd).
--
-- Pembagian bit rnd:
--   rf1 [ 3: 0] perbarui a_l      r1  [ 7: 4] perkalian DOM GF(2^4) a_h*a_l
--   rf2 [ 9: 8] perbarui d_l      r2  [11:10] perkalian DOM GF(2^2) d_h*d_l
--   rf3 [13:12] perbarui D        r3a [15:14] perkalian DOM GF(2^2) d_h*D
--   r3b [17:16] perkalian DOM GF(2^2) (d_l+d_h)*D
--   r4a [21:18] perkalian DOM GF(2^4) a_h*dinv
--   r4b [25:22] perkalian DOM GF(2^4) (a_l+a_h)*dinv
--
-- Notasi sinyal: akhiran _0 untuk share 0 (domain A), _1 untuk share 1 (domain B).
-- "in" = suku dalam-domain (a_i*b_i), "cr" = suku silang yang sudah
-- dibagi ulang menggunakan randomness (a_i*b_j xor r). Keduanya disimpan di register,
-- integrasi (XOR in+cr) dilakukan setelah register.
-- =====================================================================
library ieee;
use ieee.std_logic_1164.all;
use work.aes_masked_pkg.all;

entity dom_sbox is
    port (
        clk       : in  std_logic;
        rst       : in  std_logic;                       -- Reset sinkron, hanya membersihkan penanda valid pada pipeline.
        in_valid  : in  std_logic;
        x0, x1    : in  mbyte_t;                         -- Share input.
        rnd       : in  std_logic_vector(25 downto 0);   -- Bit randomness baru.
        out_valid : out std_logic;
        y0, y1    : out mbyte_t                          -- Share output.
    );
end entity dom_sbox;

architecture rtl of dom_sbox is
    -- Pembagian bit randomness.
    signal rf1, r1, r4a, r4b : gf16_t;
    signal rf2, r2, rf3, r3a, r3b : gf4_t;

    -- R0: pemetaan linear masukan.
    signal r0_0, r0_1 : mbyte_t := (others => '0');
    -- R1: mask refresh pada a_l.
    signal r1_ah0, r1_ah1, r1_al0, r1_al1 : gf16_t := (others => '0');
    -- R2: perkalian DOM a_h * a_l (a_h dan a_l juga ditunda).
    signal r2_in0, r2_in1, r2_cr0, r2_cr1 : gf16_t := (others => '0');
    signal r2_ah0, r2_ah1, r2_al0, r2_al1 : gf16_t := (others => '0');
    signal m1_0, m1_1, d_0, d_1 : gf16_t;
    -- R3: mask refresh pada d_l.
    signal r3_dh0, r3_dh1, r3_dl0, r3_dl1 : gf4_t := (others => '0');
    signal r3_ah0, r3_ah1, r3_al0, r3_al1 : gf16_t := (others => '0');
    -- R4: perkalian DOM d_h * d_l.
    signal r4_in0, r4_in1, r4_cr0, r4_cr1 : gf4_t := (others => '0');
    signal r4_dh0, r4_dh1, r4_dl0, r4_dl1 : gf4_t := (others => '0');
    signal r4_ah0, r4_ah1, r4_al0, r4_al1 : gf16_t := (others => '0');
    signal m2_0, m2_1, dp_0, dp_1, dd_0, dd_1 : gf4_t;
    -- R5: mask refresh pada D = (d')^-1.
    signal r5_D0, r5_D1, r5_dh0, r5_dh1, r5_dl0, r5_dl1 : gf4_t := (others => '0');
    signal r5_ah0, r5_ah1, r5_al0, r5_al1 : gf16_t := (others => '0');
    signal s_0, s_1 : gf4_t;
    -- R6: perkalian DOM dh*D dan (dl+dh)*D.
    signal r6_ina0, r6_ina1, r6_cra0, r6_cra1 : gf4_t := (others => '0');
    signal r6_inb0, r6_inb1, r6_crb0, r6_crb1 : gf4_t := (others => '0');
    signal r6_ah0, r6_ah1, r6_al0, r6_al1 : gf16_t := (others => '0');
    signal dinv_0, dinv_1, t_0, t_1 : gf16_t;
    -- R7: perkalian DOM a_h*dinv dan (a_l+a_h)*dinv.
    signal r7_ina0, r7_ina1, r7_cra0, r7_cra1 : gf16_t := (others => '0');
    signal r7_inb0, r7_inb1, r7_crb0, r7_crb1 : gf16_t := (others => '0');
    signal inv_0, inv_1 : mbyte_t;
    -- R8: keluaran.
    signal r8_0, r8_1 : mbyte_t := (others => '0');

    signal vpipe : std_logic_vector(8 downto 0) := (others => '0');
begin
    rf1 <= rnd(3 downto 0);    r1  <= rnd(7 downto 4);
    rf2 <= rnd(9 downto 8);    r2  <= rnd(11 downto 10);
    rf3 <= rnd(13 downto 12);  r3a <= rnd(15 downto 14);
    r3b <= rnd(17 downto 16);  r4a <= rnd(21 downto 18);
    r4b <= rnd(25 downto 22);

    -- KOMBINASIONAL ANTAR-REGISTER
    -- Penggabungan perkalian DOM pertama dan penskalaan kuadrat -> d = NU*ah^2 + ah*al + al^2
    m1_0 <= r2_in0 xor r2_cr0;
    m1_1 <= r2_in1 xor r2_cr1;
    d_0  <= gf16_nsq(r2_ah0) xor m1_0 xor gf16_sq(r2_al0);
    d_1  <= gf16_nsq(r2_ah1) xor m1_1 xor gf16_sq(r2_al1);

    -- Penggabungan perkalian DOM kedua, d' = LAMBDA*dh^2 + dh*dl + dl^2; invers GF(2^2) adalah kuadrat.
    m2_0 <= r4_in0 xor r4_cr0;
    m2_1 <= r4_in1 xor r4_cr1;
    dp_0 <= gf4_lsq(r4_dh0) xor m2_0 xor gf4_sq(r4_dl0);
    dp_1 <= gf4_lsq(r4_dh1) xor m2_1 xor gf4_sq(r4_dl1);
    dd_0 <= gf4_sq(dp_0);
    dd_1 <= gf4_sq(dp_1);

    s_0 <= r5_dl0 xor r5_dh0;
    s_1 <= r5_dl1 xor r5_dh1;

    -- d^-1 = ( dh*D , (dl+dh)*D )
    dinv_0 <= (r6_ina0 xor r6_cra0) & (r6_inb0 xor r6_crb0);
    dinv_1 <= (r6_ina1 xor r6_cra1) & (r6_inb1 xor r6_crb1);
    t_0 <= r6_al0 xor r6_ah0;
    t_1 <= r6_al1 xor r6_ah1;

    -- Invers tower field = ( ah*dinv , (al+ah)*dinv )
    inv_0 <= (r7_ina0 xor r7_cra0) & (r7_inb0 xor r7_crb0);
    inv_1 <= (r7_ina1 xor r7_cra1) & (r7_inb1 xor r7_crb1);

    -- REGISTER PIPELINE 
    process(clk)
    begin
        if rising_edge(clk) then
            -- R0: pemetaan linear AES ke tower field untuk tiap share.
            r0_0 <= lin_map(ROWS_M, x0);
            r0_1 <= lin_map(ROWS_M, x1);

            -- R1: mask refresh pada a_l (a_h, a_l = nibble atas dan bawah).
            r1_ah0 <= r0_0(7 downto 4);
            r1_ah1 <= r0_1(7 downto 4);
            r1_al0 <= r0_0(3 downto 0) xor rf1;
            r1_al1 <= r0_1(3 downto 0) xor rf1;

            -- R2: DOM-independent multiplier GF(2^4): a_h * a_l.
            r2_in0 <= gf16_mul(r1_ah0, r1_al0);
            r2_in1 <= gf16_mul(r1_ah1, r1_al1);
            r2_cr0 <= gf16_mul(r1_ah0, r1_al1) xor r1;
            r2_cr1 <= gf16_mul(r1_ah1, r1_al0) xor r1;
            r2_ah0 <= r1_ah0;  r2_ah1 <= r1_ah1;
            r2_al0 <= r1_al0;  r2_al1 <= r1_al1;

            -- R3: mask refresh pada d_l (d = nibble hasil kombinasi, dh/dl = 2 bit).
            r3_dh0 <= d_0(3 downto 2);
            r3_dh1 <= d_1(3 downto 2);
            r3_dl0 <= d_0(1 downto 0) xor rf2;
            r3_dl1 <= d_1(1 downto 0) xor rf2;
            r3_ah0 <= r2_ah0;  r3_ah1 <= r2_ah1;
            r3_al0 <= r2_al0;  r3_al1 <= r2_al1;

            -- R4: pengali DOM GF(2^2): d_h * d_l.
            r4_in0 <= gf4_mul(r3_dh0, r3_dl0);
            r4_in1 <= gf4_mul(r3_dh1, r3_dl1);
            r4_cr0 <= gf4_mul(r3_dh0, r3_dl1) xor r2;
            r4_cr1 <= gf4_mul(r3_dh1, r3_dl0) xor r2;
            r4_dh0 <= r3_dh0;  r4_dh1 <= r3_dh1;
            r4_dl0 <= r3_dl0;  r4_dl1 <= r3_dl1;
            r4_ah0 <= r3_ah0;  r4_ah1 <= r3_ah1;
            r4_al0 <= r3_al0;  r4_al1 <= r3_al1;

            -- R5: mask refresh pada D = (d')^-1.
            r5_D0  <= dd_0 xor rf3;
            r5_D1  <= dd_1 xor rf3;
            r5_dh0 <= r4_dh0;  r5_dh1 <= r4_dh1;
            r5_dl0 <= r4_dl0;  r5_dl1 <= r4_dl1;
            r5_ah0 <= r4_ah0;  r5_ah1 <= r4_ah1;
            r5_al0 <= r4_al0;  r5_al1 <= r4_al1;

            -- R6: dua pengali DOM GF(2^2): d_h*D dan (d_l+d_h)*D.
            r6_ina0 <= gf4_mul(r5_dh0, r5_D0);
            r6_ina1 <= gf4_mul(r5_dh1, r5_D1);
            r6_cra0 <= gf4_mul(r5_dh0, r5_D1) xor r3a;
            r6_cra1 <= gf4_mul(r5_dh1, r5_D0) xor r3a;
            r6_inb0 <= gf4_mul(s_0, r5_D0);
            r6_inb1 <= gf4_mul(s_1, r5_D1);
            r6_crb0 <= gf4_mul(s_0, r5_D1) xor r3b;
            r6_crb1 <= gf4_mul(s_1, r5_D0) xor r3b;
            r6_ah0 <= r5_ah0;  r6_ah1 <= r5_ah1;
            r6_al0 <= r5_al0;  r6_al1 <= r5_al1;

            -- R7: dua pengali DOM GF(2^4): a_h*dinv dan (a_l+a_h)*dinv.
            r7_ina0 <= gf16_mul(r6_ah0, dinv_0);
            r7_ina1 <= gf16_mul(r6_ah1, dinv_1);
            r7_cra0 <= gf16_mul(r6_ah0, dinv_1) xor r4a;
            r7_cra1 <= gf16_mul(r6_ah1, dinv_0) xor r4a;
            r7_inb0 <= gf16_mul(t_0, dinv_0);
            r7_inb1 <= gf16_mul(t_1, dinv_1);
            r7_crb0 <= gf16_mul(t_0, dinv_1) xor r4b;
            r7_crb1 <= gf16_mul(t_1, dinv_0) xor r4b;

            -- R8: pemetaan balik dan transformasi afin; linear per share, 0x63 hanya pada share 0.
            r8_0 <= lin_map(ROWS_OUT, inv_0) xor x"63";
            r8_1 <= lin_map(ROWS_OUT, inv_1);

            -- Penanda valid pada setiap tahap pipeline.
            if rst = '1' then
                vpipe <= (others => '0');
            else
                vpipe <= vpipe(7 downto 0) & in_valid;
            end if;
        end if;
    end process;

    y0        <= r8_0;
    y1        <= r8_1;
    out_valid <= vpipe(8);
end architecture rtl;
