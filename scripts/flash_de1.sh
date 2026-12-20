#!/usr/bin/env bash
# Skrip pemrograman bitstream (.sof) ke board Terasic DE1 Cyclone II (EP2C20F484C7).
# Penggunaan:
#   bash scripts/flash_de1.sh sesudah   # Program AES-Sesudah (DOM, KEY1, dan share kunci)
#   bash scripts/flash_de1.sh sebelum   # Program AES-Sebelum (baseline tanpa masking)
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
QUARTUS_BIN="${QUARTUS_BIN:-/home/yuulinx/altera/13.0sp1/quartus/bin}"
TARGET="${1:-sesudah}"

case "$TARGET" in
    sesudah)
        SOF="$ROOT_DIR/fpga_sesudah/output_files/aes_de1_fixed.sof"
        ;;
    sebelum)
        SOF="$ROOT_DIR/fpga_sebelum/output_files/aes_de1_fixed.sof"
        ;;
    *)
        echo "Penggunaan: $0 [sesudah|sebelum]"
        exit 1
        ;;
esac

if [ ! -f "$SOF" ]; then
    echo "ERROR: File bitstream belum ada: $SOF"
    echo "Jalankan dulu: bash sim/run_quartus_bench.sh"
    exit 1
fi

echo "=== Mengecek koneksi JTAG USB-Blaster DE1 ==="
"$QUARTUS_BIN/jtagconfig" || {
    echo "ERROR: USB-Blaster tidak terdeteksi. Pastikan DE1 menyala, kabel USB-Blaster terpasang,"
    echo "dan udev rule Altera USB-Blaster (VID 09fb) sudah aktif."
    exit 1
}

echo "=== Flashing $TARGET ke Cyclone II EP2C20F484C7 ==="
echo "Bitstream: $SOF"
"$QUARTUS_BIN/quartus_pgm" -m jtag -o "p;$SOF"
echo "=== FLASH SELESAI ($TARGET) ==="
