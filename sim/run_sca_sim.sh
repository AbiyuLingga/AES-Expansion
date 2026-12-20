#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
QUESTA_BIN="${QUESTA_BIN:-/home/yuulinx/altera_lite/25.1std/questa_fse/bin}"
export SALT_LICENSE_SERVER="${SALT_LICENSE_SERVER:-/home/yuulinx/.altera.quartus/questa_lic.dat}"
OUT_DIR="$ROOT_DIR/sim/out"
WORK_DIR="$OUT_DIR/work_sca"
mkdir -p "$OUT_DIR" "$WORK_DIR"

VLIB="$QUESTA_BIN/vlib"
VMAP="$QUESTA_BIN/vmap"
VCOM="$QUESTA_BIN/vcom"
VSIM="$QUESTA_BIN/vsim"

cd "$WORK_DIR"
rm -rf work lib_sebelum lib_sesudah modelsim.ini
"$VLIB" work >/dev/null
"$VLIB" lib_sebelum >/dev/null
"$VLIB" lib_sesudah >/dev/null
"$VMAP" lib_sebelum lib_sebelum >/dev/null
"$VMAP" lib_sesudah lib_sesudah >/dev/null

echo "=== Compiling RTL libraries into lib_sebelum and lib_sesudah ==="
"$VCOM" -93 -quiet -work lib_sebelum \
    "$ROOT_DIR/fpga_sebelum/aes128_keyexp_pkg.vhd" \
    "$ROOT_DIR/fpga_sebelum/aes128_keyexp.vhd"

"$VCOM" -93 -quiet -work lib_sesudah \
    "$ROOT_DIR/fpga_sesudah/aes_masked_pkg.vhd" \
    "$ROOT_DIR/fpga_sesudah/lfsr_prng.vhd" \
    "$ROOT_DIR/fpga_sesudah/dom_sbox.vhd" \
    "$ROOT_DIR/fpga_sesudah/dom_sbox_ctrl.vhd" \
    "$ROOT_DIR/fpga_sesudah/aes128_keyexp_ws.vhd"

echo "=== Compiling VHDL-2008 SCA probe testbenches ==="
"$VCOM" -2008 -quiet -work work \
    "$ROOT_DIR/sim/tb_sca_sbox.vhd" \
    "$ROOT_DIR/sim/tb_sca_keyexp.vhd"

echo "=== Running tb_sca_sbox (2000 TVLA + 2000 CPA traces) ==="
"$VSIM" -c -t 1ns work.tb_sca_sbox -do "run -all; quit -f" > "$OUT_DIR/sca_sbox.log" 2>&1
if grep -qE "\*\* (Error|Failure):" "$OUT_DIR/sca_sbox.log"; then
    echo "FAIL: tb_sca_sbox"
    grep -E "\*\* (Error|Failure):" "$OUT_DIR/sca_sbox.log" | head -n 20
    exit 1
fi
grep "Note: PASS" "$OUT_DIR/sca_sbox.log" || true
mv -f sca_sbox_tvla.csv sca_sbox_cpa.csv "$OUT_DIR/"

echo "=== Running tb_sca_keyexp (1000 traces x 3 cores) ==="
"$VSIM" -c -t 1ns work.tb_sca_keyexp -do "run -all; quit -f" > "$OUT_DIR/sca_keyexp.log" 2>&1
if grep -qE "\*\* (Error|Failure):" "$OUT_DIR/sca_keyexp.log"; then
    echo "FAIL: tb_sca_keyexp"
    grep -E "\*\* (Error|Failure):" "$OUT_DIR/sca_keyexp.log" | head -n 20
    exit 1
fi
grep "Note: PASS" "$OUT_DIR/sca_keyexp.log" || true
mv -f sca_ke_sebelum.csv sca_ke_sesudah_masked.csv sca_ke_sesudah_ctrl.csv "$OUT_DIR/"

echo "=== SCA TRACE GENERATION COMPLETE ==="
ls -lh "$OUT_DIR"/sca_*.csv
