#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
QUARTUS_BIN="${QUARTUS_BIN:-/home/yuulinx/altera/13.0sp1/quartus/bin}"
QUESTA_BIN="${QUESTA_BIN:-/home/yuulinx/altera_lite/25.1std/questa_fse/bin}"
export SALT_LICENSE_SERVER="${SALT_LICENSE_SERVER:-/home/yuulinx/.altera.quartus/questa_lic.dat}"

Q_MAP="$QUARTUS_BIN/quartus_map"
Q_FIT="$QUARTUS_BIN/quartus_fit"
Q_ASM="$QUARTUS_BIN/quartus_asm"
Q_STA="$QUARTUS_BIN/quartus_sta"
Q_EDA="$QUARTUS_BIN/quartus_eda"
Q_POW="$QUARTUS_BIN/quartus_pow"

OUT_DIR="$ROOT_DIR/sim/out/quartus"
mkdir -p "$OUT_DIR"

compile_target() {
    local dir="$1"
    local proj="$2"
    local rev="$3"
    local do_asm="$4"
    local do_eda="$5"
    local tag="$6"
    local log="$OUT_DIR/${tag}.log"

    echo "=== Quartus II 13.0sp1 Compile: $tag ($dir / $rev) ==="
    (
        set -e
        cd "$dir"
        "$Q_MAP" "$proj" -c "$rev"
        "$Q_FIT" "$proj" -c "$rev"
        "$Q_ASM" "$proj" -c "$rev"
        "$Q_STA" "$proj" -c "$rev"
        if [ "$do_eda" = "1" ]; then
            "$Q_EDA" --simulation --tool=modelsim_oem --format=vhdl "$proj" -c "$rev"
        fi
        "$Q_POW" "$proj" -c "$rev"
    ) > "$log" 2>&1 || {
        echo "FAIL: Quartus compile failed for $tag — tail of $log:"
        tail -n 40 "$log"
        exit 1
    }
    echo "<<< OK: $tag"
}

# 1. Uji core dengan kondisi setara (virtual pin pada EP2C20F484C7).
compile_target "$ROOT_DIR/fpga_sebelum" "core_only" "core_only" "0" "1" "sebelum_core"
compile_target "$ROOT_DIR/fpga_sesudah" "core_only" "core_only" "0" "1" "sesudah_core"

# 2. Kompilasi sistem DE1 Cyclone II lengkap (menghasilkan bitstream .sof).
compile_target "$ROOT_DIR/fpga_sebelum" "aes_de1_fixed" "aes_de1_fixed" "1" "0" "sebelum_de1"
compile_target "$ROOT_DIR/fpga_sesudah" "aes_de1_fixed" "aes_de1_fixed" "1" "0" "sesudah_de1"

# 3. Pembuatan VCD gate-level setelah fitting dan PowerPlay berbasis VCD untuk kedua rancangan core_only.
echo "=== Post-fit Gate-Level VCD PowerPlay Refinement (Cyclone II netlist) ==="
VCD_WORK="$OUT_DIR/work_gate_vcd"
mkdir -p "$VCD_WORK"
CYC_SIM_LIB="/home/yuulinx/altera/13.0sp1/quartus/eda/sim_lib"

run_gate_vcd_pow() {
    local name="$1"
    local fpga_dir="$2"
    local tb_file="$3"
    local tb_entity="$4"
    local vho_file="$fpga_dir/simulation/modelsim/core_only.vho"
    local vcd_file="$OUT_DIR/${name}_gate.vcd"
    local log="$OUT_DIR/${name}_gate_pow.log"

    if [ ! -f "$vho_file" ]; then
        echo "WARN: $vho_file not found, skipping VCD-driven PowerPlay for $name"
        return 0
    fi
    (
        cd "$VCD_WORK"
        rm -rf "work_${name}"
        "$QUESTA_BIN/vlib" "work_${name}" >/dev/null
        if [ ! -d cycloneii ]; then
            "$QUESTA_BIN/vlib" cycloneii >/dev/null
            "$QUESTA_BIN/vmap" cycloneii cycloneii >/dev/null
            "$QUESTA_BIN/vcom" -93 -quiet -work cycloneii \
                "$CYC_SIM_LIB/cycloneii_atoms.vhd" \
                "$CYC_SIM_LIB/cycloneii_components.vhd"
        fi
        "$QUESTA_BIN/vmap" work "work_${name}" >/dev/null
        "$QUESTA_BIN/vcom" -93 -quiet -work "work_${name}" "$vho_file"
        if [ "$name" = "sebelum_core" ]; then
            "$QUESTA_BIN/vcom" -93 -quiet -work "work_${name}" \
                "$fpga_dir/aes128_keyexp_pkg.vhd" \
                "$fpga_dir/tb_vectors_pkg.vhd" \
                "$tb_file"
        else
            "$QUESTA_BIN/vcom" -93 -quiet -work "work_${name}" \
                "$fpga_dir/tb_vectors_pkg.vhd" \
                "$tb_file"
        fi
        local run_cmd="run -all"
        if [ "$name" = "sesudah_core" ]; then
            run_cmd="run 3 us"
        fi
        "$QUESTA_BIN/vsim" -c -t 1ps -voptargs="+acc -suppress 14408" -suppress 16154 "work_${name}.${tb_entity}" \
            -do "vcd file $vcd_file; vcd add -r /${tb_entity}/dut/*; $run_cmd; vcd flush; quit -f"
    ) > "$log" 2>&1 && {
        echo "  Generated post-fit VCD: $(ls -lh "$vcd_file" | awk '{print $5}') — running VCD-driven quartus_pow..."
        (
            cd "$fpga_dir"
            "$Q_POW" core_only -c core_only \
                --input_vcd="$vcd_file" \
                --default_input_io_toggle_rate=12.5% \
                --vcd_filter_glitches=off
        ) >> "$log" 2>&1 && echo "  <<< VCD-driven PowerPlay OK: $name" || {
            echo "  WARN: VCD-driven quartus_pow fell back to vectorless (see $log)"
        }
    } || {
        echo "  WARN: Post-fit gate VCD sim failed for $name (keeping vectorless PowerPlay; see $log)"
    }
}

run_gate_vcd_pow "sebelum_core" "$ROOT_DIR/fpga_sebelum" "$ROOT_DIR/fpga_sebelum/tb_core_50mhz.vhd" "tb_core_50mhz"
run_gate_vcd_pow "sesudah_core" "$ROOT_DIR/fpga_sesudah" "$ROOT_DIR/fpga_sesudah/tb_core_bench_wrap.vhd" "tb_core_bench_wrap"

echo "=== QUARTUS BENCHMARK COMPLETE ==="
ls -lh "$ROOT_DIR/fpga_sebelum/output_files/"*.sof "$ROOT_DIR/fpga_sesudah/output_files/"*.sof 2>/dev/null || true
