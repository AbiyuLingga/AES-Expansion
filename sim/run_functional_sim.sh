#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
QUESTA_BIN="${QUESTA_BIN:-/home/yuulinx/altera_lite/25.1std/questa_fse/bin}"
export SALT_LICENSE_SERVER="${SALT_LICENSE_SERVER:-/home/yuulinx/.altera.quartus/questa_lic.dat}"
OUT_DIR="$ROOT_DIR/sim/out"
WORK_ROOT="$OUT_DIR/work_func"
mkdir -p "$OUT_DIR" "$WORK_ROOT"

VLIB="$QUESTA_BIN/vlib"
VCOM="$QUESTA_BIN/vcom"
VSIM="$QUESTA_BIN/vsim"

run_sim() {
    local name="$1"
    local workdir="$2"
    local entity="$3"
    local do_cmds="$4"
    local log="$OUT_DIR/${name}.log"
    echo ">>> Running Questa simulation: $name ($entity)"
    (cd "$workdir" && "$VSIM" -c -t 1ns "$entity" -do "$do_cmds") > "$log" 2>&1
    if grep -qE "\*\* (Error|Failure):" "$log"; then
        echo "FAIL: $name — see $log"
        grep -E "\*\* (Error|Failure):" "$log" | head -n 20
        exit 1
    fi
    grep -E "Note: (PASS|Test )" "$log" | tail -n 15 || true
    echo "<<< PASS: $name"
}

echo "=== [1/2] Compiling fpga_sebelum ==="
mkdir -p "$WORK_ROOT/sebelum"
(
    cd "$WORK_ROOT/sebelum"
    rm -rf work
    "$VLIB" work >/dev/null
    "$VCOM" -93 -quiet \
        "$ROOT_DIR/fpga_sebelum/aes128_keyexp_pkg.vhd" \
        "$ROOT_DIR/fpga_sebelum/aes128_keyexp.vhd" \
        "$ROOT_DIR/fpga_sebelum/uart_tx_8n1.vhd" \
        "$ROOT_DIR/fpga_sebelum/uart_rx_8n1.vhd" \
        "$ROOT_DIR/fpga_sebelum/uart_key_parser.vhd" \
        "$ROOT_DIR/fpga_sebelum/aes_uart_dump.vhd" \
        "$ROOT_DIR/fpga_sebelum/aes_de1_fixed.vhd" \
        "$ROOT_DIR/fpga_sebelum/tb_vectors_pkg.vhd" \
        "$ROOT_DIR/fpga_sebelum/tb_aes128_keyexp.vhd" \
        "$ROOT_DIR/fpga_sebelum/tb_full_uart.vhd"
)

run_sim "sebelum_core" "$WORK_ROOT/sebelum" "work.tb_aes128_keyexp" \
    "vcd file $OUT_DIR/wave_sebelum.vcd; vcd add /tb_aes128_keyexp/clk /tb_aes128_keyexp/rst /tb_aes128_keyexp/start /tb_aes128_keyexp/key_in /tb_aes128_keyexp/round_key /tb_aes128_keyexp/round_index /tb_aes128_keyexp/valid /tb_aes128_keyexp/done /tb_aes128_keyexp/busy /tb_aes128_keyexp/dut/state /tb_aes128_keyexp/dut/sbox_reg; run -all; vcd flush; quit -f"

run_sim "sebelum_uart" "$WORK_ROOT/sebelum" "work.tb_full_uart" \
    "run 6 ms; quit -f"

echo "=== [2/2] Compiling fpga_sesudah ==="
mkdir -p "$WORK_ROOT/sesudah"
(
    cd "$WORK_ROOT/sesudah"
    rm -rf work
    "$VLIB" work >/dev/null
    "$VCOM" -93 -quiet \
        "$ROOT_DIR/fpga_sesudah/aes_masked_pkg.vhd" \
        "$ROOT_DIR/fpga_sesudah/lfsr_prng.vhd" \
        "$ROOT_DIR/fpga_sesudah/dom_sbox.vhd" \
        "$ROOT_DIR/fpga_sesudah/dom_sbox_ctrl.vhd" \
        "$ROOT_DIR/fpga_sesudah/aes128_keyexp_ws.vhd" \
        "$ROOT_DIR/fpga_sesudah/uart_tx_8n1.vhd" \
        "$ROOT_DIR/fpga_sesudah/uart_rx_8n1.vhd" \
        "$ROOT_DIR/fpga_sesudah/uart_key_parser.vhd" \
        "$ROOT_DIR/fpga_sesudah/aes_uart_dump.vhd" \
        "$ROOT_DIR/fpga_sesudah/aes_de1_fixed.vhd" \
        "$ROOT_DIR/fpga_sesudah/tb_vectors_pkg.vhd" \
        "$ROOT_DIR/fpga_sesudah/tb_dom_sbox_ctrl.vhd" \
        "$ROOT_DIR/fpga_sesudah/tb_aes128_keyexp_ws.vhd" \
        "$ROOT_DIR/fpga_sesudah/tb_full_uart.vhd"
)

run_sim "sesudah_dom_sbox" "$WORK_ROOT/sesudah" "work.tb_dom_sbox_ctrl" \
    "run -all; quit -f"

run_sim "sesudah_core" "$WORK_ROOT/sesudah" "work.tb_aes128_keyexp_ws" \
    "vcd file $OUT_DIR/wave_sesudah.vcd; vcd add /tb_aes128_keyexp_ws/clk /tb_aes128_keyexp_ws/rst /tb_aes128_keyexp_ws/start /tb_aes128_keyexp_ws/mask_en /tb_aes128_keyexp_ws/key_in /tb_aes128_keyexp_ws/round_key /tb_aes128_keyexp_ws/share0_out /tb_aes128_keyexp_ws/share1_out /tb_aes128_keyexp_ws/round_index /tb_aes128_keyexp_ws/valid /tb_aes128_keyexp_ws/done /tb_aes128_keyexp_ws/busy /tb_aes128_keyexp_ws/dut/state /tb_aes128_keyexp_ws/dut/sb_x0 /tb_aes128_keyexp_ws/dut/sb_x1 /tb_aes128_keyexp_ws/dut/sb_y0 /tb_aes128_keyexp_ws/dut/sb_y1; run -all; vcd flush; quit -f"

run_sim "sesudah_uart" "$WORK_ROOT/sesudah" "work.tb_full_uart" \
    "run -all; quit -f"

echo "=== ALL 5 FUNCTIONAL TESTBENCHES PASSED ==="
ls -lh "$OUT_DIR"/wave_*.vcd
