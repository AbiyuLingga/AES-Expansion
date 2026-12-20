
-- aes_masked_pkg : aritmetika medan komposit GF(((2^2)^2)^2) untuk DOM S-Box
-- VHDL-93, sintesis Quartus II (Cyclone II).
--
-- Susunan tower field yang digunakan (diverifikasi terhadap S-Box FIPS-197 oleh tb_dom_sbox_ctrl):
--   GF(2^2) = GF(2)[W]/(W^2 + W + 1)            elemen 2 bit  (b1 b0)
--   GF(2^4) = GF(2^2)[Y]/(Y^2 + Y + LAMBDA)     LAMBDA = 0x2
--   GF(2^8) = GF(2^4)[Z]/(Z^2 + Z + NU)         NU     = 0x8
-- Matriks isomorfisme AES(0x11B) ke tower field: ROWS_M
-- Matriks isomorfisme balik dan bagian linear transformasi afin: ROWS_OUT
-- Konstanta afin 0x63 hanya ditambahkan pada share 0.

library ieee;
use ieee.std_logic_1164.all;

package aes_masked_pkg is
    subtype gf4_t   is std_logic_vector(1 downto 0);
    subtype gf16_t  is std_logic_vector(3 downto 0);
    subtype mbyte_t is std_logic_vector(7 downto 0);
    subtype mword_t is std_logic_vector(31 downto 0);
    subtype key128_t is std_logic_vector(127 downto 0);

    -- rows(j) = mask baris untuk bit output j: y(j) = parity(rows(j) AND x)
    type rows8_t is array (0 to 7) of mbyte_t;

    constant LAMBDA   : gf4_t  := "10";
    constant NU       : gf16_t := x"8";
    constant ROWS_M   : rows8_t := (x"03", x"34", x"9C", x"68", x"70", x"0C", x"DE", x"A0");
    constant ROWS_OUT : rows8_t := (x"5B", x"35", x"A9", x"9B", x"BF", x"74", x"30", x"2C");

    function gf4_mul  (a, b : gf4_t)  return gf4_t;
    function gf4_sq   (a : gf4_t)     return gf4_t;
    function gf4_lsq  (a : gf4_t)     return gf4_t;   -- LAMBDA * a^2
    function gf16_mul (a, b : gf16_t) return gf16_t;
    function gf16_sq  (a : gf16_t)    return gf16_t;
    function gf16_nsq (a : gf16_t)    return gf16_t;  -- NU * a^2
    function lin_map  (rows : rows8_t; x : mbyte_t) return mbyte_t;
    function m_rotword(w : mword_t)   return mword_t;
    function m_xtime  (x : mbyte_t)   return mbyte_t;
end package aes_masked_pkg;

package body aes_masked_pkg is

    function gf4_mul (a, b : gf4_t) return gf4_t is
        variable c1, c0 : std_logic;
    begin
        c1 := (a(1) and b(1)) xor (a(1) and b(0)) xor (a(0) and b(1));
        c0 := (a(1) and b(1)) xor (a(0) and b(0));
        return c1 & c0;
    end function;

    function gf4_sq (a : gf4_t) return gf4_t is
    begin
        return gf4_mul(a, a);
    end function;

    function gf4_lsq (a : gf4_t) return gf4_t is
    begin
        return gf4_mul(LAMBDA, gf4_mul(a, a));
    end function;

    function gf16_mul (a, b : gf16_t) return gf16_t is
        variable a1, a0, b1, b0, hh, c1, c0 : gf4_t;
    begin
        a1 := a(3 downto 2);  a0 := a(1 downto 0);
        b1 := b(3 downto 2);  b0 := b(1 downto 0);
        hh := gf4_mul(a1, b1);
        c1 := hh xor gf4_mul(a1, b0) xor gf4_mul(a0, b1);
        c0 := gf4_mul(hh, LAMBDA) xor gf4_mul(a0, b0);
        return c1 & c0;
    end function;

    function gf16_sq (a : gf16_t) return gf16_t is
    begin
        return gf16_mul(a, a);
    end function;

    function gf16_nsq (a : gf16_t) return gf16_t is
    begin
        return gf16_mul(NU, gf16_mul(a, a));
    end function;

    function lin_map (rows : rows8_t; x : mbyte_t) return mbyte_t is
        variable y : mbyte_t;
        variable t : std_logic;
        variable m : mbyte_t;
    begin
        for j in 0 to 7 loop
            m := rows(j) and x;
            t := '0';
            for i in 0 to 7 loop
                t := t xor m(i);
            end loop;
            y(j) := t;
        end loop;
        return y;
    end function;

    function m_rotword (w : mword_t) return mword_t is
    begin
        return w(23 downto 0) & w(31 downto 24);
    end function;

    function m_xtime (x : mbyte_t) return mbyte_t is
    begin
        if x(7) = '1' then
            return (x(6 downto 0) & '0') xor x"1B";
        else
            return x(6 downto 0) & '0';
        end if;
    end function;

end package body aes_masked_pkg;
