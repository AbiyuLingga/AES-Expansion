#!/usr/bin/env python3
"""Parse Quartus II 13.0sp1 reports (.fit.summary, .sta.rpt, .pow.rpt) for all 4
Cyclone II EP2C20F484C7 targets into sim/results/quartus_comparison.json and
sim/results/comparison_summary.md.
"""
from __future__ import annotations
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RES_DIR = ROOT / "sim" / "results"
RES_DIR.mkdir(parents=True, exist_ok=True)


def parse_int_comma(s: str) -> int:
    return int(s.replace(",", "").strip())


def parse_fit_summary(path: Path) -> dict:
    txt = path.read_text(encoding="utf-8", errors="replace")
    out = {}

    m = re.search(r"Total logic elements\s*:\s*([\d,]+)\s*/\s*([\d,]+)\s*\(\s*([^)]+)\)", txt)
    if m:
        out["total_les"] = parse_int_comma(m.group(1))
        out["device_les"] = parse_int_comma(m.group(2))
        out["le_pct"] = round(out["total_les"] / out["device_les"] * 100.0, 2)

    m = re.search(r"Total combinational functions\s*:\s*([\d,]+)", txt)
    if m:
        out["comb_luts"] = parse_int_comma(m.group(1))

    m = re.search(r"Dedicated logic registers\s*:\s*([\d,]+)", txt)
    if m:
        out["registers"] = parse_int_comma(m.group(1))

    m = re.search(r"Total pins\s*:\s*([\d,]+)\s*/\s*([\d,]+)", txt)
    if m:
        out["pins_used"] = parse_int_comma(m.group(1))
        out["pins_total"] = parse_int_comma(m.group(2))

    m = re.search(r"Total memory bits\s*:\s*([\d,]+)", txt)
    if m:
        out["memory_bits"] = parse_int_comma(m.group(1))

    return out


def parse_sta_rpt(path: Path) -> dict:
    txt = path.read_text(encoding="utf-8", errors="replace").replace("\r\n", "\n")
    out: dict = {}

    # Contoh tabel Slow Model Fmax Summary:
    # ; Slow Model Fmax Summary ;
    # +---+...+
    # ; Fmax ; Restricted Fmax ; Clock Name ; Note ;
    # +---+...+
    # ; 53.18 MHz ; 53.18 MHz ; CLOCK_50 ; ;
    # +---+...+
    fmax_section = re.search(
        r";\s*Slow Model Fmax Summary\s*;.*?\+[-+]+\+\n;[^\n]+\n\+[-+]+\+\n(.*?)\+[-+]+\+",
        txt,
        flags=re.S,
    )
    if fmax_section:
        rows = re.findall(r";\s*([\d.]+)\s*MHz\s*;\s*([\d.]+)\s*MHz\s*;\s*([^;]+?)\s*;", fmax_section.group(1))
        if rows:
            fmax_vals = [float(r[0]) for r in rows]
            rest_vals = [float(r[1]) for r in rows]
            out["fmax_mhz"] = round(min(fmax_vals), 2)
            out["restricted_fmax_mhz"] = round(min(rest_vals), 2)
            out["clock_name"] = rows[0][2].strip()

    setup_section = re.search(
        r";\s*Slow Model Setup Summary\s*;.*?\+[-+]+\+\n;[^\n]+\n\+[-+]+\+\n(.*?)\+[-+]+\+",
        txt,
        flags=re.S,
    )
    if setup_section:
        m = re.search(r";\s*[^;]+;\s*([-\d.]+)\s*;\s*([-\d.]+)\s*;", setup_section.group(1))
        if m:
            out["setup_slack_ns"] = round(float(m.group(1)), 3)
            out["setup_tns_ns"] = round(float(m.group(2)), 3)

    hold_section = re.search(
        r";\s*Slow Model Hold Summary\s*;.*?\+[-+]+\+\n;[^\n]+\n\+[-+]+\+\n(.*?)\+[-+]+\+",
        txt,
        flags=re.S,
    )
    if hold_section:
        m = re.search(r";\s*[^;]+;\s*([-\d.]+)\s*;\s*([-\d.]+)\s*;", hold_section.group(1))
        if m:
            out["hold_slack_ns"] = round(float(m.group(1)), 3)

    out["timing_met_50mhz"] = bool(
        out.get("fmax_mhz", 0) >= 50.0
        and out.get("setup_slack_ns", -1) >= 0.0
        and out.get("hold_slack_ns", -1) >= 0.0
    )
    return out


def parse_entity_fit_row(fit_rpt: Path, entity_pattern: str, device_les: int = 18752) -> dict | None:
    if not fit_rpt.exists():
        return None
    txt = fit_rpt.read_text(encoding="utf-8", errors="replace").replace("\r\n", "\n")
    m = re.search(
        rf";\s*{entity_pattern}\s*;\s*(\d+)\s*\(\d+\)\s*;\s*(\d+)\s*\(\d+\)\s*;[^;]*;[^;]*;[^;]*;[^;]*;[^;]*;[^;]*;[^;]*;[^;]*;\s*(\d+)\s*\(\d+\)\s*;\s*(\d+)\s*\(\d+\)\s*;\s*(\d+)\s*\(\d+\)",
        txt,
    )
    if not m:
        return None
    total_les = int(m.group(1))
    regs = int(m.group(2))
    lut_only = int(m.group(3))
    lut_reg = int(m.group(5))
    return {
        "total_les": total_les,
        "device_les": device_les,
        "le_pct": round(total_les / device_les * 100.0, 2),
        "comb_luts": lut_only + lut_reg,
        "registers": regs,
    }


def parse_pow_rpt(path: Path) -> dict:
    txt = path.read_text(encoding="utf-8", errors="replace")
    out: dict = {}

    def grab_mw(label: str) -> float | None:
        m = re.search(rf"{re.escape(label)}\s*;\s*([\d.]+)\s*mW", txt)
        return round(float(m.group(1)), 2) if m else None

    out["total_thermal_mw"] = grab_mw("Total Thermal Power Dissipation")
    out["core_dynamic_mw"] = grab_mw("Core Dynamic Thermal Power Dissipation")
    out["core_static_mw"] = grab_mw("Core Static Thermal Power Dissipation")
    out["io_thermal_mw"] = grab_mw("I/O Thermal Power Dissipation")

    m = re.search(r"Power Estimation Confidence\s*;\s*([^;]+);", txt)
    if m:
        out["confidence"] = m.group(1).strip()

    m = re.search(r"Signal activities.*?VCD|Input File Name\s*;\s*([^;\n]+)", txt, flags=re.I)
    out["source"] = "VCD-driven" if ".vcd" in txt.lower() else "Vectorless (Quartus PowerPlay)"
    return out


def enrich_timing_metrics(entry: dict, cycles: int, clock_mhz: float = 50.0) -> dict:
    entry["cycles_k0_to_k10"] = cycles
    entry["latency_50mhz_us"] = round(cycles / clock_mhz, 3)
    entry["throughput_50mhz_kps"] = round((clock_mhz * 1e6) / cycles, 1)
    fmax = entry.get("sta", {}).get("fmax_mhz")
    if fmax:
        entry["latency_fmax_us"] = round(cycles / fmax, 3)
        entry["throughput_fmax_kps"] = round((fmax * 1e6) / cycles, 1)
    dyn = entry.get("power", {}).get("core_dynamic_mw")
    if dyn is not None:
        # Energi per key expansion (nJ) = daya (mW) * waktu (us) = nJ.
        entry["core_dynamic_energy_nj"] = round(dyn * entry["latency_50mhz_us"], 2)
    return entry


def main() -> None:
    targets = [
        ("sebelum_core", "AES-Sebelum Core (Unmasked)", ROOT / "fpga_sebelum" / "output_core_only", "core_only", 20),
        ("sesudah_core", "AES-Sesudah Core (DOM Masked)", ROOT / "fpga_sesudah" / "output_core_only", "core_only", 640),
        ("sebelum_de1", "AES-Sebelum Full DE1 System", ROOT / "fpga_sebelum" / "output_files", "aes_de1_fixed", 20),
        ("sesudah_de1", "AES-Sesudah Full DE1 System", ROOT / "fpga_sesudah" / "output_files", "aes_de1_fixed", 640),
    ]

    result: dict = {
        "device": "Altera Cyclone II EP2C20F484C7 (Terasic DE1)",
        "quartus_version": "Quartus II 13.0 SP1 Web Edition",
        "clock_target_mhz": 50.0,
        "targets": {},
    }

    for key, label, out_dir, rev, cycles in targets:
        fit = parse_fit_summary(out_dir / f"{rev}.fit.summary")
        if key == "sesudah_core":
            # Laporkan entitas aes128_keyexp_ws saja, tanpa wrapper mux 3:1 penyesuai pin, agar perbandingan dilakukan dengan kondisi setara.
            pure = parse_entity_fit_row(out_dir / f"{rev}.fit.rpt", r"\|aes128_keyexp_ws:u_core\|")
            dom = parse_entity_fit_row(out_dir / f"{rev}.fit.rpt", r"\|dom_sbox:u_sbox\|")
            if pure:
                fit["wrapper_total_les"] = fit["total_les"]
                fit.update(pure)
            if dom:
                fit["dom_sbox_les"] = dom["total_les"]
                fit["dom_sbox_registers"] = dom["registers"]
        sta = parse_sta_rpt(out_dir / f"{rev}.sta.rpt")
        pow_d = parse_pow_rpt(out_dir / f"{rev}.pow.rpt")
        sof_path = out_dir / f"{rev}.sof"
        entry = {
            "label": label,
            "fit": fit,
            "sta": sta,
            "power": pow_d,
            "sof_exists": sof_path.exists(),
            "sof_path": str(sof_path) if sof_path.exists() else None,
        }
        enrich_timing_metrics(entry, cycles)
        result["targets"][key] = entry

    # Rasio untuk ringkasan hasil.
    sc = result["targets"]["sebelum_core"]
    mc = result["targets"]["sesudah_core"]
    sd = result["targets"]["sebelum_de1"]
    md = result["targets"]["sesudah_de1"]

    result["ratios"] = {
        "core_le_ratio": round(mc["fit"]["total_les"] / max(1, sc["fit"]["total_les"]), 2),
        "core_lut_ratio": round(mc["fit"]["comb_luts"] / max(1, sc["fit"]["comb_luts"]), 2),
        "core_reg_ratio": round(mc["fit"]["registers"] / max(1, sc["fit"]["registers"]), 2),
        "core_latency_ratio": round(mc["cycles_k0_to_k10"] / sc["cycles_k0_to_k10"], 2),
        "de1_le_ratio": round(md["fit"]["total_les"] / max(1, sd["fit"]["total_les"]), 2),
        "de1_reg_ratio": round(md["fit"]["registers"] / max(1, sd["fit"]["registers"]), 2),
    }

    out_json = RES_DIR / "quartus_comparison.json"
    out_json.write_text(json.dumps(result, indent=2), encoding="utf-8")

    # Buat juga tabel Markdown untuk laporan dan presentasi.
    md_lines = [
        "# Perbandingan Hardware Cyclone II EP2C20F484C7 (Quartus II 13.0sp1)",
        "",
        "## 1. Perbandingan Core Murni (Apple-to-Apple, Entitas Core Murni)",
        "",
        "| Metrik | AES-Sebelum (`aes128_keyexp`) | AES-Sesudah (`aes128_keyexp_ws` DOM) | Rasio / Delta |",
        "|---|---:|---:|---:|",
        f"| Total Logic Elements (LE) | {sc['fit']['total_les']:,} ({sc['fit']['le_pct']}%) | {mc['fit']['total_les']:,} ({mc['fit']['le_pct']}%) | {result['ratios']['core_le_ratio']}x |",
        f"| Combinational LUTs | {sc['fit']['comb_luts']:,} | {mc['fit']['comb_luts']:,} | {result['ratios']['core_lut_ratio']}x |",
        f"| Dedicated Registers (FF) | {sc['fit']['registers']:,} | {mc['fit']['registers']:,} | {result['ratios']['core_reg_ratio']}x |",
        f"| Fmax Slow Model (MHz) | {sc['sta'].get('fmax_mhz')} MHz | {mc['sta'].get('fmax_mhz')} MHz | {round(mc['sta'].get('fmax_mhz',0)/max(1e-6,sc['sta'].get('fmax_mhz',1)),2)}x |",
        f"| Setup Slack @ 50 MHz | {sc['sta'].get('setup_slack_ns')} ns | {mc['sta'].get('setup_slack_ns')} ns | Timing Met: {mc['sta'].get('timing_met_50mhz')} |",
        f"| Latensi (Clock Cycles K0->K10) | {sc['cycles_k0_to_k10']} clk | {mc['cycles_k0_to_k10']} clk | {result['ratios']['core_latency_ratio']}x |",
        f"| Latensi @ 50 MHz (µs) | {sc['latency_50mhz_us']} µs | {mc['latency_50mhz_us']} µs | +{round(mc['latency_50mhz_us']-sc['latency_50mhz_us'],2)} µs |",
        f"| Core Dynamic Power (mW) | {sc['power'].get('core_dynamic_mw')} mW ({sc['power'].get('source')}) | {mc['power'].get('core_dynamic_mw')} mW ({mc['power'].get('source')}) | — |",
        f"| Total Thermal Power (mW) | {sc['power'].get('total_thermal_mw')} mW | {mc['power'].get('total_thermal_mw')} mW | — |",
        "",
        "## 2. Perbandingan Full DE1 System (`aes_de1_fixed` + UART + 7-Segment)",
        "",
        "| Metrik | AES-Sebelum DE1 | AES-Sesudah DE1 (Masked + Shares + KEY1) | Rasio |",
        "|---|---:|---:|---:|",
        f"| Total Logic Elements (LE) | {sd['fit']['total_les']:,} ({sd['fit']['le_pct']}%) | {md['fit']['total_les']:,} ({md['fit']['le_pct']}%) | {result['ratios']['de1_le_ratio']}x |",
        f"| Combinational LUTs | {sd['fit']['comb_luts']:,} | {md['fit']['comb_luts']:,} | — |",
        f"| Dedicated Registers (FF) | {sd['fit']['registers']:,} | {md['fit']['registers']:,} | {result['ratios']['de1_reg_ratio']}x |",
        f"| Fmax Slow Model (MHz) | {sd['sta'].get('fmax_mhz')} MHz | {md['sta'].get('fmax_mhz')} MHz | — |",
        f"| Setup Slack @ 50 MHz | {sd['sta'].get('setup_slack_ns')} ns | {md['sta'].get('setup_slack_ns')} ns | — |",
        f"| Total Thermal Power (mW) | {sd['power'].get('total_thermal_mw')} mW | {md['power'].get('total_thermal_mw')} mW | — |",
        f"| Bitstream `.sof` Ready | {sd['sof_exists']} | {md['sof_exists']} | — |",
    ]
    (RES_DIR / "comparison_summary.md").write_text("\n".join(md_lines) + "\n", encoding="utf-8")

    print(f"Wrote {out_json} and comparison_summary.md")
    print("\n".join(md_lines))


if __name__ == "__main__":
    main()
