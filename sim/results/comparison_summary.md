# Perbandingan Hardware Cyclone II EP2C20F484C7 (Quartus II 13.0sp1)

## 1. Perbandingan Core Murni (Apple-to-Apple, Entitas Core Murni)

| Metrik | AES-Sebelum (`aes128_keyexp`) | AES-Sesudah (`aes128_keyexp_ws` DOM) | Rasio / Delta |
|---|---:|---:|---:|
| Total Logic Elements (LE) | 984 (5.25%) | 1,568 (8.36%) | 1.59x |
| Combinational LUTs | 984 | 1,379 | 1.4x |
| Dedicated Registers (FF) | 177 | 1,190 | 6.72x |
| Fmax Slow Model (MHz) | 111.2 MHz | 138.97 MHz | 1.25x |
| Setup Slack @ 50 MHz | 11.007 ns | 12.804 ns | Timing Met: True |
| Latensi (Clock Cycles K0->K10) | 20 clk | 640 clk | 32.0x |
| Latensi @ 50 MHz (µs) | 0.4 µs | 12.8 µs | +12.4 µs |
| Core Dynamic Power (mW) | 12.26 mW (VCD-driven) | 12.4 mW (VCD-driven) | — |
| Total Thermal Power (mW) | 198.87 mW | 115.37 mW | — |

## 2. Perbandingan Full DE1 System (`aes_de1_fixed` + UART + 7-Segment)

| Metrik | AES-Sebelum DE1 | AES-Sesudah DE1 (Masked + Shares + KEY1) | Rasio |
|---|---:|---:|---:|
| Total Logic Elements (LE) | 4,103 (21.88%) | 11,287 (60.19%) | 2.75x |
| Combinational LUTs | 3,876 | 8,492 | — |
| Dedicated Registers (FF) | 2,094 | 5,979 | 2.86x |
| Fmax Slow Model (MHz) | 64.34 MHz | 53.18 MHz | — |
| Setup Slack @ 50 MHz | 4.458 ns | 1.195 ns | — |
| Total Thermal Power (mW) | 123.39 mW | 213.69 mW | — |
| Bitstream `.sof` Ready | True | True | — |
