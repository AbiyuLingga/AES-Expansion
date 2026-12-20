#!/usr/bin/env python3
"""Parse Questa VCD files (wave_sebelum.vcd, wave_sesudah.vcd) into compact JSON
for the interactive RTL waveform viewer in the presentation Web Dashboard.

Handles Questa's scalar-expanded VHDL vectors:
  $var wire 1 $ round_key [127] $end
  ...
  $var wire 1 ~ round_key [0] $end
"""
from __future__ import annotations
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT_DIR = ROOT / "sim" / "out"
RES_DIR = ROOT / "sim" / "results"
RES_DIR.mkdir(parents=True, exist_ok=True)


def parse_vcd(path: Path) -> tuple[dict[str, tuple[str, int | None]], dict[str, int], list[tuple[int, list[tuple[str, str]]]]]:
    """Return:
      id_info : vid -> (full_bus_name, bit_index_or_None)
      widths  : full_bus_name -> bit_width (for scalar-expanded buses)
      events  : list of (time_ns, list of (vid, val))
    """
    id_info: dict[str, tuple[str, int | None]] = {}
    max_bit: dict[str, int] = {}
    scope_stack: list[str] = []
    events: list[tuple[int, list[tuple[str, str]]]] = []
    cur_t = 0
    cur_evs: list[tuple[str, str]] = []
    in_defs = True

    with path.open("r", encoding="utf-8", errors="replace") as f:
        for raw in f:
            line = raw.strip()
            if not line:
                continue
            if in_defs:
                if line.startswith("$scope"):
                    parts = line.split()
                    if len(parts) >= 3:
                        scope_stack.append(parts[2])
                elif line.startswith("$upscope"):
                    if scope_stack:
                        scope_stack.pop()
                elif line.startswith("$var"):
                    # Contoh format:
                    #   $var wire 1 ! clk $end
                    #   $var wire 1 $ key_in [127] $end
                    #   $var wire 8 $ byte_sig[7:0] $end
                    parts = line.split()
                    if len(parts) >= 5:
                        vid = parts[3]
                        ref_tokens = [p for p in parts[4:] if p != "$end"]
                        ref_str = " ".join(ref_tokens)
                        m_bit = re.fullmatch(r"([^\s\[]+)\s*\[(\d+)\]", ref_str)
                        if m_bit:
                            bname = "/".join(scope_stack + [m_bit.group(1)])
                            bidx = int(m_bit.group(2))
                            id_info[vid] = (bname, bidx)
                            if bidx > max_bit.get(bname, -1):
                                max_bit[bname] = bidx
                        else:
                            clean = re.sub(r"\s*\[\d+:\d+\]$", "", ref_str)
                            bname = "/".join(scope_stack + [clean])
                            id_info[vid] = (bname, None)
                elif line.startswith("$enddefinitions"):
                    in_defs = False
            else:
                if line.startswith("$"):
                    continue
                if line.startswith("#"):
                    if cur_evs:
                        events.append((cur_t, cur_evs))
                        cur_evs = []
                    cur_t = int(line[1:])
                elif line[0] in ("0", "1", "x", "X", "z", "Z", "u", "U"):
                    vid = line[1:].strip()
                    if vid in id_info:
                        cur_evs.append((vid, line[0].upper()))
                elif line[0] in ("b", "B"):
                    parts = line.split()
                    if len(parts) == 2 and parts[1] in id_info:
                        cur_evs.append((parts[1], parts[0][1:].upper()))
    if cur_evs:
        events.append((cur_t, cur_evs))

    widths = {k: v + 1 for k, v in max_bit.items()}
    return id_info, widths, events


def bits_to_hex(bits: list[str], hex_w: int) -> str:
    # bits[0] = LSB, bits[-1] = MSB; balik urutan menjadi MSB..LSB.
    s = "".join(reversed(bits))
    if any(c not in "01" for c in s):
        return "X" * hex_w
    return f"{int(s, 2):0{hex_w}X}"


def sample_on_rising_clk(
    id_info: dict[str, tuple[str, int | None]],
    widths: dict[str, int],
    events: list[tuple[int, list[tuple[str, str]]]],
    clk_key: str,
    wanted: dict[str, tuple[str, int]],
    t_start: int,
    t_end: int,
) -> list[dict]:
    """Maintain reassembled scalar/vector state and sample right after each rising clock edge."""
    scalars: dict[str, str] = {}
    vectors: dict[str, list[str]] = {k: ["0"] * w for k, w in widths.items()}

    def apply(evs: list[tuple[str, str]]) -> None:
        for vid, val in evs:
            name, bidx = id_info[vid]
            if bidx is None:
                scalars[name] = val
            else:
                vectors[name][bidx] = val

    samples: list[dict] = []
    prev_clk = "0"
    n_ev = len(events)

    for idx, (t, evs) in enumerate(events):
        apply(evs)
        clk_now = scalars.get(clk_key, prev_clk)
        if clk_now == "1" and prev_clk != "1":
            # Periksa rentang waktu +0..+1 ns jika pembaruan register terjadi pada tepi clock.
            if t_start <= t <= t_end:
                row: dict = {"t_ns": t}
                for short_name, (full_key, hex_w) in wanted.items():
                    if hex_w == 0:
                        row[short_name] = scalars.get(full_key, "0")
                    elif full_key in vectors:
                        row[short_name] = bits_to_hex(vectors[full_key], hex_w)
                    else:
                        raw = scalars.get(full_key, "0")
                        row[short_name] = f"{int(raw, 2):0{hex_w}X}" if all(c in "01" for c in raw) else "X"
                samples.append(row)
        prev_clk = clk_now
    return samples


def build_waveforms() -> dict:
    res: dict = {}

    # 1. AES-Sebelum (tb_aes128_keyexp: periode clock 10 ns, uji NIST pertama mulai sekitar 50 ns).
    id_s, w_s, ev_s = parse_vcd(OUT_DIR / "wave_sebelum.vcd")
    wanted_seb = {
        "rst": ("tb_aes128_keyexp/rst", 0),
        "start": ("tb_aes128_keyexp/start", 0),
        "valid": ("tb_aes128_keyexp/valid", 0),
        "done": ("tb_aes128_keyexp/done", 0),
        "busy": ("tb_aes128_keyexp/busy", 0),
        "round_index": ("tb_aes128_keyexp/round_index", 1),
        "round_key": ("tb_aes128_keyexp/round_key", 32),
        "sbox_reg": ("tb_aes128_keyexp/dut/sbox_reg", 8),
    }
    seb_all = sample_on_rising_clk(id_s, w_s, ev_s, "tb_aes128_keyexp/clk", wanted_seb, 0, 400)
    start_idx = next((i for i, r in enumerate(seb_all) if r["start"] == "1"), 0)
    seb_window = seb_all[max(0, start_idx - 2) : start_idx + 24]
    off = start_idx - max(0, start_idx - 2)
    for i, r in enumerate(seb_window):
        r["cycle"] = i - off
    res["sebelum"] = {
        "title": "AES-Sebelum (Unmasked Baseline — 2 Clock/Round, Total 20 Clock K0->K10)",
        "clock_period_ns": 10,
        "fpga_clock_mhz": 50,
        "total_cycles_k0_to_k10": 20,
        "samples": seb_window,
    }

    # 2. AES-Sesudah (tb_aes128_keyexp_ws: periode clock 20 ns pada 50 MHz).
    id_m, w_m, ev_m = parse_vcd(OUT_DIR / "wave_sesudah.vcd")
    wanted_ses = {
        "rst": ("tb_aes128_keyexp_ws/rst", 0),
        "start": ("tb_aes128_keyexp_ws/start", 0),
        "mask_en": ("tb_aes128_keyexp_ws/mask_en", 0),
        "valid": ("tb_aes128_keyexp_ws/valid", 0),
        "done": ("tb_aes128_keyexp_ws/done", 0),
        "busy": ("tb_aes128_keyexp_ws/busy", 0),
        "round_index": ("tb_aes128_keyexp_ws/round_index", 1),
        "round_key": ("tb_aes128_keyexp_ws/round_key", 32),
        "share0": ("tb_aes128_keyexp_ws/share0_out", 32),
        "share1": ("tb_aes128_keyexp_ws/share1_out", 32),
        "sb_x0": ("tb_aes128_keyexp_ws/dut/sb_x0", 2),
        "sb_x1": ("tb_aes128_keyexp_ws/dut/sb_x1", 2),
        "sb_y0": ("tb_aes128_keyexp_ws/dut/sb_y0", 2),
        "sb_y1": ("tb_aes128_keyexp_ws/dut/sb_y1", 2),
    }
    ses_all = sample_on_rising_clk(id_m, w_m, ev_m, "tb_aes128_keyexp_ws/clk", wanted_ses, 0, 60000)
    starts = [i for i, r in enumerate(ses_all) if r["start"] == "1"]
    s1 = starts[0] if len(starts) >= 1 else 0
    s3 = starts[2] if len(starts) >= 3 else 0

    def extract_window(s_idx: int, n_cycles: int = 68) -> list[dict]:
        win = [dict(r) for r in ses_all[max(0, s_idx - 2) : s_idx + n_cycles]]
        o = s_idx - max(0, s_idx - 2)
        for i, r in enumerate(win):
            r["cycle"] = i - o
        return win

    def extract_round_events(s_idx: int) -> list[dict]:
        events = []
        for i in range(s_idx, min(len(ses_all), s_idx + 660)):
            r = ses_all[i]
            if r["valid"] == "1":
                events.append({
                    "cycle": i - s_idx,
                    "t_ns": r["t_ns"],
                    "round": int(r["round_index"], 16),
                    "round_key": r["round_key"],
                    "share0": r["share0"],
                    "share1": r["share1"],
                    "mask_en": r["mask_en"],
                })
                if r["done"] == "1":
                    break
        return events

    res["sesudah_masked"] = {
        "title": "AES-Sesudah DOM Masked (SW8=0 / mask_en=1 — 64 Clock/Round, Total 640 Clock)",
        "clock_period_ns": 20,
        "fpga_clock_mhz": 50,
        "total_cycles_k0_to_k10": 640,
        "samples_round1": extract_window(s1, 68),
        "round_events": extract_round_events(s1),
    }
    res["sesudah_unmasked"] = {
        "title": "AES-Sesudah Kontrol Tanpa Mask (SW8=1 / mask_en=0 — Share 0 = 0)",
        "clock_period_ns": 20,
        "fpga_clock_mhz": 50,
        "total_cycles_k0_to_k10": 640,
        "samples_round1": extract_window(s3, 68),
        "round_events": extract_round_events(s3),
    }
    return res


if __name__ == "__main__":
    data = build_waveforms()
    out_file = RES_DIR / "waveforms.json"
    out_file.write_text(json.dumps(data, indent=2), encoding="utf-8")
    print(f"Wrote {out_file} ({out_file.stat().st_size} bytes)")
    e0 = data["sesudah_masked"]["round_events"][0]
    e10 = data["sesudah_masked"]["round_events"][-1]
    print(f"Verified Sesudah K00: {e0['round_key']} | S0={e0['share0'][:12]}.. | S1={e0['share1'][:12]}..")
    print(f"Verified Sesudah K10: {e10['round_key']} | S0={e10['share0'][:12]}.. | S1={e10['share1'][:12]}..")
    assert e0["round_key"] == "2B7E151628AED2A6ABF7158809CF4F3C"
    assert e10["round_key"] == "D014F9A8C9EE2589E13F0CC8B6630CA6"
    assert (int(e10["share0"], 16) ^ int(e10["share1"], 16)) == int(e10["round_key"], 16)
    print("PASS: assertion waveform VCD")
