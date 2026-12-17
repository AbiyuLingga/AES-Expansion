# Panduan Presentasi & Demo Live — AES-128 Key Expansion (DOM Masked) pada FPGA Terasic DE1 Cyclone II

Dokumen ini adalah panduan ringkas untuk presentasi 5–7 menit di depan dosen penguji (Tugas Besar Sistem Digital Kelompok 22).

---

## 1. Persiapan Sebelum Presentasi (2 Menit)

1. **Hubungkan Hardware DE1 Cyclone II**:
   - Colokkan adaptor daya DE1 + kabel **USB-Blaster** (untuk flash `.sof`) + kabel **USB-to-RS232 DB9** ke port RS-232 (MAX232) DE1.
   - Pastikan saklar board awal: **`SW8 = 0` (bawah, Masking AKTIF)** dan **`SW9 = 0` (bawah, tampilkan Round Key)**.
2. **Flash Bitstream AES-Sesudah ke DE1**:
   ```bash
   bash scripts/flash_de1.sh sesudah
   ```
   *(Jika ingin membandingkan langsung dengan versi lama di board fisik: `bash scripts/flash_de1.sh sebelum`.)*
3. **Pastikan Akses Serial Port (Linux)**:
   - Cek port: `ls -l /dev/ttyUSB*` (pastikan user tergabung di grup `dialout`, atau di Windows cek Device Manager `COMx`).
4. **Jalankan Web Dashboard Lokal (100% Offline, Tanpa Wi-Fi)**:
   ```bash
   python3 demo/server.py --port 8080
   ```
   Buka browser di **`http://127.0.0.1:8080`**.

---

## 2. Alur Presentasi 5 Menit di Depan Dosen

### Menit 0:00–0:30 — Masalah & Tujuan
- AES-128 aman secara matematis, tetapi implementasi hardware tanpa proteksi membocorkan kunci lewat konsumsi daya dinamis CMOS ($P_{\text{dinamis}} \approx \alpha C_L V_{DD}^2 f$).
- Jika 1 round key AES-128 bocor, seluruh master key dapat dihitung mundur.
- Solusi: **First-Order Domain-Oriented Masking (DOM)** pada S-Box (Canright composite field $GF(2^8) \to GF(2^4) \to GF(2^2)$) dengan 2-share Boolean masking ($x = x_0 \oplus x_1$) dan fresh randomness LFSR 26 bit/clock.

### Menit 0:30–2:30 — Live Demo End-to-End di Tab 1 (`Live Demo DE1`)
1. Pilih port serial (`/dev/ttyUSB0` / `COMx`) dan pastikan mode **`DE1 Konfirmasi Tombol KEY1`**.
2. Minta dosen memasukkan **Plaintext** dan **Master Key (32 hex)** bebas (atau klik preset NIST / Acak).
3. Klik **`Mulai Demo (Encrypt → DE1 → Decrypt)`**:
   - **Stage 1 (Laptop)**: Tunjukkan **Ciphertext (hex)**, **IV**, dan **HMAC-SHA256** hasil enkripsi di laptop.
   - **Stage 2 (Kirim Key ke DE1)**: Dashboard berhenti dengan banner kuning **"Menunggu Konfirmasi Fisik KEY1"** — tunjukkan ke dosen bahwa pada papan DE1, **`LEDG3` menyala** (key diterima) dan **`LEDG0` berkedip ~1,5 Hz** menunggu tombol.
   - **Stage 3 (Hardware Execution)**: Minta dosen **menekan tombol `KEY1` sendiri** pada papan DE1 → dalam ~0,11 detik, DE1 mengeksekusi DOM Masked Key Expansion (`640 clock = 12,80 µs @ 50 MHz`) dan mengalirkan `K00..K10`, `Share 0 (A)`, `Share 1 (B)`, serta status `MASK=ON` balik ke laptop.
   - **Stage 4 (Decrypt di Laptop)**: Laptop mendekripsi ciphertext **hanya memakai 11 round key yang diterima dari FPGA DE1** → plaintext kembali **PASS 100%**.

### Menit 2:30–3:30 — Bukti Fisik Hardware & Live Masking
1. **Cocokkan 7-Segment DE1 (`HEX3..HEX0`)**: Klik satu baris ronde di tabel (mis. `K10`, Page 0), atur saklar `SW6..SW0` sesuai Helper di kanan layar → tunjukkan 4 digit hex pada board DE1 **persis sama** dengan layar laptop.
2. **Bukti Randomness Share (LFSR 50 MHz)**:
   - Klik **`Dengarkan KEY1 (Re-Run / SW8)`** lalu tekan **`KEY1`** di DE1 sekali lagi.
   - Tunjukkan kotak **Riwayat Eksekusi DE1**: **`Share 0` dan `Share 1` berubah acak total**, tetapi **`Share 0 ⊕ Share 1 == Round Key`** selalu 100% sama!
   - Geser **`SW9 = 1`** pada DE1 (`SW7 = 0` untuk Share 0, `SW7 = 1` untuk Share 1) untuk melihat nilai share langsung di 7-segment DE1.
3. **Bukti Toggle Masking Live (`SW8`)**:
   - Geser **`SW8` ke atas (1 = OFF)** → tunjukkan **`LEDR0` mati**.
   - Klik **`Dengarkan KEY1`** lalu tekan **`KEY1`** → dashboard melaporkan **`MASK = OFF`**, **`Share 0 = 0000...0000`**, dan **`Share 1 = Round Key` (terekspos mentah)**.
   - Kembalikan **`SW8 = 0`** (`LEDR0` menyala kembali).

### Menit 3:30–4:30 — Bukti Ilmiah Kebocoran Daya di Tab 2 (`Side-Channel TVLA & CPA`)
- Tunjukkan bahwa evaluasi menggunakan **aktivitas switching register RTL nyata** dari Questa Altera 25.2 (bukan kurva sintetis):
  - **TVLA S-Box (2.000 trace)**: Unmasked `|t| = 26,62` (**FAIL > 4,5**) dan kontrol `SW8=1` `|t| = 25,36` (**FAIL**) turun drastis menjadi **`|t| = 1,06` (HD) / `1,94` (HW) — PASS (< 4,5)** saat DOM Masking aktif (`SW8=0`).
  - **CPA 256-Key Attack**: Kunci rahasia `0x2B` terbongkar di peringkat **#1 dalam 20 trace** (Unmasked) dan **150 trace** (`SW8=1`), sedangkan pada DOM Masked (`SW8=0`) tersembunyi di peringkat **#148/256** (noise floor).
  - **TVLA Key Expansion (1.000 trace)**: `AES-Sebelum` `|t| = 31,47` (**FAIL**) & kontrol `SW8=1` `46,78` (**FAIL**), sedangkan datapath internal ter-masking (`580 FF`) turun ke **`|t| = 2,17` (PASS < 4,5)**.

### Menit 4:30–5:00 — Perbandingan Hardware Cyclone II di Tab 3 & Waveform di Tab 4
- Tunjukkan tabel nyata **Quartus II 13.0 SP1** pada `Cyclone II EP2C20F484C7` (Core Only & Full DE1): Logic Elements, Registers, Fmax (> 50 MHz, timing met), Latensi (`0,40 µs` vs `12,80 µs`), dan PowerPlay (`mW`).
- Tekankan kesimpulan sesuai prioritas dosen (*#1 Security, #2 Time Efficiency*): arsitektur *Word-Serial* (1 DOM S-Box) menjaga area tetap ringkas dan waktu ekspansi `12,80 µs` jauh lebih kecil (< 0,02%) dari waktu transfer UART (~110 ms).

---

## 3. Antisipasi Pertanyaan Kritis Dosen (Q&A)

1. **"Kenapa tidak mengukur daya fisik dengan osiloskop langsung di DE1?"**
   - Board Terasic DE1 Cyclone II tidak menyediakan jumper *shunt resistor* terisolasi pada rail inti `VCCINT 1.2V`; memodifikasi jalur daya PCB berisiko merusak board. Sebagai alternatif standar riset *hardware security*, evaluasi kebocoran dilakukan melalui **simulasi aktivitas switching RTL (Hamming Distance/Weight) di Questa 25.2** (TVLA & CPA) ditambah **Quartus II PowerPlay Power Analyzer** untuk estimasi daya Cyclone II.
2. **"Bukankah ketika `out_key = share0 xor share1` dikirim ke UART, nilai round key muncul dalam bentuk tidak ter-masking?"**
   - Benar, dan itu sudah kami tunjukkan secara transparan di Tab 2 (checkbox *batas output recombination* pada cycle 0 dan 64). Pada demo ini rekombinasi sengaja dilakukan di batas antarmuka UART/7-segment agar round key bisa dipakai untuk dekripsi software di laptop dan diverifikasi dosen. Pada implementasi chip kriptografi penuh (seperti OpenTitan yang kami rujuk di laporan), `share0_out` dan `share1_out` diteruskan langsung ke cipher AES ter-masking tanpa pernah direkombinasi.
3. **"Kenapa pakai LFSR, apakah aman untuk produksi?"**
   - Untuk tujuan edukasi dan demonstrasi pada Cyclone II tanpa TRNG hardware, LFSR 128-bit yang di-*unroll* (`OUT_W` langkah per clock) menyediakan 26 bit segar tiap clock dengan resource minimal. Untuk aplikasi produksi komersial, sumber keacakan wajib diganti dengan TRNG/CSPRNG kriptografis.
4. **"Bagaimana saya tahu laptop tidak diam-diam menghitung key expansion sendiri di Python?"**
   - Ada 4 lapis bukti: (1) mode `W` membuat laptop berhenti total sampai dosen menekan `KEY1` di DE1; (2) 7-segment fisik `HEX3..HEX0` menampilkan slice 16-bit yang persis sama dengan laptop; (3) menekan `KEY1` lagi mengubah Share 0 & Share 1 secara acak dari LFSR 50 MHz di DE1, dan menggeser `SW8=1` mengubah Share 0 menjadi nol secara real-time; (4) mencabut kabel RS-232 atau menahan `KEY0` reset membuat dekripsi gagal/timeout.
