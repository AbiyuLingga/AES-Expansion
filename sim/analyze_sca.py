#!/usr/bin/env python3
"""Side-Channel Power Analysis (TVLA Welch's t-test, CPA 256-key Pearson,
and Mangard Key Expansion HW Correlation) on real Questa RTL switching traces.

Outputs:
  - sim/results/sca_results.json
  - sim/results/fig_tvla_sbox.svg
  - sim/results/fig_cpa_sbox.svg
  - sim/results/fig_tvla_keyexp.svg
  - sim/results/fig_trace_progression.svg
"""
from __future__ import annotations
import csv
import json
import sys
from pathlib import Path
import numpy as np

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "demo"))
from aes_reference import aes_sbox, key_expansion  # noqa: E402

OUT_DIR = ROOT / "sim" / "out"
RES_DIR = ROOT / "sim" / "results"
RES_DIR.mkdir(parents=True, exist_ok=True)

SBOX = np.array([aes_sbox(i) for i in range(256)], dtype=np.uint8)
POPCOUNT8 = np.array([bin(i).count("1") for i in range(256)], dtype=np.float64)
TVLA_THRESHOLD = 4.5
CPA_SECRET_KEY = 0x2B


def welch_t_test(traces: np.ndarray, groups: np.ndarray) -> np.ndarray:
    """Compute Welch's t-statistic per clock cycle for group==0 (Fixed) vs group==1 (Random)."""
    g0 = traces[groups == 0]
    g1 = traces[groups == 1]
    n0, n1 = g0.shape[0], g1.shape[0]
    m0 = g0.mean(axis=0)
    m1 = g1.mean(axis=0)
    v0 = g0.var(axis=0, ddof=1)
    v1 = g1.var(axis=0, ddof=1)
    denom = np.sqrt(v0 / n0 + v1 / n1)
    t = np.zeros_like(m0, dtype=np.float64)
    mask = denom > 1e-12
    t[mask] = (m0[mask] - m1[mask]) / denom[mask]
    return t


def pearson_matrix(traces: np.ndarray, hyp: np.ndarray) -> np.ndarray:
    """Return correlation matrix R of shape (K, T) between hyp (N, K) and traces (N, T)."""
    t_c = traces - traces.mean(axis=0, keepdims=True)
    h_c = hyp - hyp.mean(axis=0, keepdims=True)
    t_norm = np.sqrt(np.sum(t_c * t_c, axis=0, keepdims=True))
    h_norm = np.sqrt(np.sum(h_c * h_c, axis=0, keepdims=True))
    denom = h_norm.T @ t_norm
    num = h_c.T @ t_c
    r = np.zeros_like(num, dtype=np.float64)
    valid = denom > 1e-12
    r[valid] = num[valid] / denom[valid]
    return r


def pearson_1d(traces: np.ndarray, target: np.ndarray) -> np.ndarray:
    """Pearson correlation of 1D target (N,) against every clock cycle of traces (N, T)."""
    return pearson_matrix(traces, target[:, None])[0]


def load_numeric_csv(path: Path) -> tuple[list[str], dict[str, np.ndarray], list[str]]:
    with path.open("r", encoding="utf-8") as f:
        reader = csv.reader(f)
        header = next(reader)
        rows = list(reader)
    cols: dict[str, np.ndarray] = {}
    key_hexes: list[str] = []
    for idx, name in enumerate(header):
        if name == "key_hex":
            key_hexes = [r[idx] for r in rows]
        else:
            cols[name] = np.array([float(r[idx]) for r in rows], dtype=np.float64)
    return header, cols, key_hexes


def extract_matrix(cols: dict[str, np.ndarray], prefix: str, n_cycles: int) -> np.ndarray:
    return np.column_stack([cols[f"{prefix}_{c}"] for c in range(n_cycles)])


def run_cpa_analysis(traces: np.ndarray, d_known: np.ndarray, secret_key: int) -> dict:
    """Run 256-key CPA using Hamming Weight of AES S-Box output HW(SBOX(d ^ k))."""
    d_int = d_known.astype(np.uint8)
    ks = np.arange(256, dtype=np.uint8)
    # (N, 256)
    hyp = POPCOUNT8[SBOX[d_int[:, None] ^ ks[None, :]]]
    R = np.abs(pearson_matrix(traces, hyp))  # (256, T)
    peak_per_key = R.max(axis=1)
    best_cycle_per_key = R.argmax(axis=1)
    order = np.argsort(-peak_per_key)
    rank = int(np.where(order == secret_key)[0][0]) + 1
    best_key = int(order[0])
    wrong_peaks = np.delete(peak_per_key, secret_key)
    max_wrong = float(wrong_peaks.max())
    correct_r = float(peak_per_key[secret_key])
    best_cycle = int(best_cycle_per_key[secret_key])

    # Perkembangan MTD: peringkat kunci terhadap jumlah trace.
    n_grid = [20, 40, 60, 80, 100, 150, 200, 300, 500, 1000, 1500, traces.shape[0]]
    n_grid = [n for n in n_grid if n <= traces.shape[0]]
    rank_prog = []
    r_prog = []
    mtd = None
    for n in n_grid:
        rn = np.abs(pearson_matrix(traces[:n], hyp[:n])).max(axis=1)
        ord_n = np.argsort(-rn)
        rk = int(np.where(ord_n == secret_key)[0][0]) + 1
        rank_prog.append(rk)
        r_prog.append(round(float(rn[secret_key]), 4))
        if rk == 1 and mtd is None:
            mtd = n

    return {
        "secret_key_hex": f"0x{secret_key:02X}",
        "recovered_key_hex": f"0x{best_key:02X}",
        "key_recovered": bool(rank == 1 and correct_r > max_wrong * 1.05),
        "correct_key_rank": rank,
        "correct_key_peak_r": round(correct_r, 4),
        "max_wrong_key_r": round(max_wrong, 4),
        "peak_cycle": best_cycle,
        "mtd_traces": mtd,
        "peak_r_all_256": [round(float(v), 4) for v in peak_per_key],
        "correct_key_r_over_time": [round(float(v), 4) for v in R[secret_key]],
        "progression_n": n_grid,
        "progression_rank": rank_prog,
        "progression_r": r_prog,
    }


def tvla_progression(traces: np.ndarray, groups: np.ndarray, steps: list[int]) -> list[float]:
    out = []
    for n in steps:
        t = welch_t_test(traces[:n], groups[:n])
        out.append(round(float(np.max(np.abs(t))), 3))
    return out


# Pembangkit grafik SVG mandiri.

def svg_line_chart(
    title: str,
    subtitle: str,
    xlabel: str,
    ylabel: str,
    series: list[dict],
    x_values: list[float] | None = None,
    hlines: list[tuple[float, str, str]] | None = None,
    y_min: float | None = None,
    y_max: float | None = None,
    width: int = 860,
    height: int = 420,
) -> str:
    pad_l, pad_r, pad_t, pad_b = 72, 28, 68, 62
    pw = width - pad_l - pad_r
    ph = height - pad_t - pad_b

    all_y = [v for s in series for v in s["y"]]
    if hlines:
        all_y.extend([h[0] for h in hlines])
    lo = min(all_y) if y_min is None else y_min
    hi = max(all_y) if y_max is None else y_max
    if hi - lo < 1e-6:
        hi = lo + 1.0
    margin = (hi - lo) * 0.08
    if y_min is None:
        lo -= margin
    if y_max is None:
        hi += margin

    max_len = max(len(s["y"]) for s in series)
    xs_ref = x_values if x_values is not None else list(range(max_len))
    x_lo, x_hi = min(xs_ref), max(xs_ref) if max(xs_ref) > min(xs_ref) else min(xs_ref) + 1

    def sx(x: float) -> float:
        return pad_l + (x - x_lo) / (x_hi - x_lo) * pw

    def sy(y: float) -> float:
        return pad_t + ph - (y - lo) / (hi - lo) * ph

    parts = [
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {width} {height}" width="{width}" height="{height}" '
        f'style="background:#0f172a;font-family:Inter,system-ui,sans-serif">',
        f'<text x="{pad_l}" y="28" fill="#f8fafc" font-size="16" font-weight="700">{title}</text>',
        f'<text x="{pad_l}" y="48" fill="#94a3b8" font-size="12">{subtitle}</text>',
        f'<rect x="{pad_l}" y="{pad_t}" width="{pw}" height="{ph}" fill="#111c33" stroke="#334155" stroke-width="1"/>',
    ]

    # Garis kisi dan penanda sumbu Y.
    n_yt = 5
    for i in range(n_yt + 1):
        yv = lo + (hi - lo) * i / n_yt
        yp = sy(yv)
        parts.append(f'<line x1="{pad_l}" y1="{yp:.1f}" x2="{pad_l+pw}" y2="{yp:.1f}" stroke="#1e293b" stroke-width="1"/>')
        parts.append(f'<text x="{pad_l-8}" y="{yp+4:.1f}" fill="#94a3b8" font-size="11" text-anchor="end">{yv:.1f}</text>')

    # Penanda sumbu X.
    n_xt = min(8, len(xs_ref) - 1) if len(xs_ref) > 1 else 1
    for i in range(n_xt + 1):
        xv = x_lo + (x_hi - x_lo) * i / n_xt
        xp = sx(xv)
        parts.append(f'<line x1="{xp:.1f}" y1="{pad_t}" x2="{xp:.1f}" y2="{pad_t+ph}" stroke="#1e293b" stroke-width="1"/>')
        lbl = f"{int(round(xv))}" if abs(xv - round(xv)) < 1e-4 else f"{xv:.1f}"
        parts.append(f'<text x="{xp:.1f}" y="{pad_t+ph+18}" fill="#94a3b8" font-size="11" text-anchor="middle">{lbl}</text>')

    # Garis batas horizontal.
    if hlines:
        for yv, col, lbl in hlines:
            if lo <= yv <= hi:
                yp = sy(yv)
                parts.append(
                    f'<line x1="{pad_l}" y1="{yp:.1f}" x2="{pad_l+pw}" y2="{yp:.1f}" '
                    f'stroke="{col}" stroke-width="1.5" stroke-dasharray="6,4"/>'
                )
                if lbl:
                    parts.append(
                        f'<text x="{pad_l+pw-6}" y="{yp-5:.1f}" fill="{col}" font-size="10.5" '
                        f'font-weight="600" text-anchor="end">{lbl}</text>'
                    )

    # Seri data.
    for s in series:
        s_xs = s.get("x", xs_ref[: len(s["y"])])
        pts = " ".join(f"{sx(x):.1f},{sy(y):.1f}" for x, y in zip(s_xs, s["y"]))
        dash = f' stroke-dasharray="{s["dash"]}"' if s.get("dash") else ""
        parts.append(
            f'<polyline fill="none" stroke="{s["color"]}" stroke-width="{s.get("width", 2.2)}"{dash} points="{pts}"/>'
        )

    # Keterangan grafik di kanan atas tajuk.
    lx = pad_l + pw
    for idx, s in enumerate(reversed(series)):
        lbl = s["label"]
        est_w = len(lbl) * 6.4 + 24
        lx -= est_w
        parts.append(f'<line x1="{lx:.1f}" y1="54" x2="{lx+14:.1f}" y2="54" stroke="{s["color"]}" stroke-width="3"/>')
        parts.append(f'<text x="{lx+18:.1f}" y="58" fill="#e2e8f0" font-size="11">{lbl}</text>')
        lx -= 12

    # Label sumbu.
    parts.append(f'<text x="{pad_l+pw/2:.1f}" y="{height-14}" fill="#cbd5e1" font-size="12" text-anchor="middle">{xlabel}</text>')
    parts.append(
        f'<text x="18" y="{pad_t+ph/2:.1f}" fill="#cbd5e1" font-size="12" text-anchor="middle" '
        f'transform="rotate(-90 18 {pad_t+ph/2:.1f})">{ylabel}</text>'
    )
    parts.append("</svg>")
    return "\n".join(parts)


def main() -> None:
    rng = np.random.default_rng(2026)

    # =========================================================================
    # 1. Pengujian S-Box terpisah: TVLA (2000 trace) dan CPA (2000 trace).
    # =========================================================================
    n_sb_cyc = 14
    _, tv_cols, _ = load_numeric_csv(OUT_DIR / "sca_sbox_tvla.csv")
    sb_grp = tv_cols["group"].astype(int)

    sb_b_hd = extract_matrix(tv_cols, "b_hd", n_sb_cyc)
    sb_b_hw = extract_matrix(tv_cols, "b_hw", n_sb_cyc)
    sb_m_hd = extract_matrix(tv_cols, "m_hd", n_sb_cyc)
    sb_m_hw = extract_matrix(tv_cols, "m_hw", n_sb_cyc)
    sb_u_hd = extract_matrix(tv_cols, "u_hd", n_sb_cyc)
    sb_u_hw = extract_matrix(tv_cols, "u_hw", n_sb_cyc)

    # Noise pengukuran dengan sigma=1,5 untuk pembanding tambahan.
    noise_sb = rng.normal(0.0, 1.5, size=sb_m_hd.shape)

    t_sb_b_hd = welch_t_test(sb_b_hd, sb_grp)
    t_sb_b_hw = welch_t_test(sb_b_hw, sb_grp)
    t_sb_m_hd = welch_t_test(sb_m_hd, sb_grp)
    t_sb_m_hw = welch_t_test(sb_m_hw, sb_grp)
    t_sb_u_hd = welch_t_test(sb_u_hd, sb_grp)
    t_sb_u_hw = welch_t_test(sb_u_hw, sb_grp)

    t_sb_b_noisy = welch_t_test(sb_b_hd + noise_sb, sb_grp)
    t_sb_m_noisy = welch_t_test(sb_m_hd + noise_sb, sb_grp)
    t_sb_u_noisy = welch_t_test(sb_u_hd + noise_sb, sb_grp)

    prog_steps = [50, 100, 200, 400, 600, 800, 1000, 1500, 2000]
    sbox_tvla = {
        "n_traces": int(len(sb_grp)),
        "n_fixed": int(np.sum(sb_grp == 0)),
        "n_random": int(np.sum(sb_grp == 1)),
        "fixed_input_hex": "0x53",
        "threshold": TVLA_THRESHOLD,
        "cycles": list(range(n_sb_cyc)),
        "baseline_unmasked": {
            "t_hd": [round(float(v), 3) for v in t_sb_b_hd],
            "t_hw": [round(float(v), 3) for v in t_sb_b_hw],
            "max_abs_t_hd": round(float(np.max(np.abs(t_sb_b_hd))), 3),
            "max_abs_t_hw": round(float(np.max(np.abs(t_sb_b_hw))), 3),
            "max_abs_t_noisy": round(float(np.max(np.abs(t_sb_b_noisy))), 3),
            "pass_tvla": bool(np.max(np.abs(t_sb_b_hd)) < TVLA_THRESHOLD and np.max(np.abs(t_sb_b_hw)) < TVLA_THRESHOLD),
            "progression_n": prog_steps,
            "progression_max_t_hd": tvla_progression(sb_b_hd, sb_grp, prog_steps),
            "progression_max_t_hw": tvla_progression(sb_b_hw, sb_grp, prog_steps),
        },
        "dom_masked_on": {
            "t_hd": [round(float(v), 3) for v in t_sb_m_hd],
            "t_hw": [round(float(v), 3) for v in t_sb_m_hw],
            "max_abs_t_hd": round(float(np.max(np.abs(t_sb_m_hd))), 3),
            "max_abs_t_hw": round(float(np.max(np.abs(t_sb_m_hw))), 3),
            "max_abs_t_noisy": round(float(np.max(np.abs(t_sb_m_noisy))), 3),
            "pass_tvla": bool(np.max(np.abs(t_sb_m_hd)) < TVLA_THRESHOLD and np.max(np.abs(t_sb_m_hw)) < TVLA_THRESHOLD),
            "progression_n": prog_steps,
            "progression_max_t_hd": tvla_progression(sb_m_hd, sb_grp, prog_steps),
            "progression_max_t_hw": tvla_progression(sb_m_hw, sb_grp, prog_steps),
        },
        "dom_ctrl_off": {
            "t_hd": [round(float(v), 3) for v in t_sb_u_hd],
            "t_hw": [round(float(v), 3) for v in t_sb_u_hw],
            "max_abs_t_hd": round(float(np.max(np.abs(t_sb_u_hd))), 3),
            "max_abs_t_hw": round(float(np.max(np.abs(t_sb_u_hw))), 3),
            "max_abs_t_noisy": round(float(np.max(np.abs(t_sb_u_noisy))), 3),
            "pass_tvla": bool(np.max(np.abs(t_sb_u_hd)) < TVLA_THRESHOLD and np.max(np.abs(t_sb_u_hw)) < TVLA_THRESHOLD),
            "progression_n": prog_steps,
            "progression_max_t_hd": tvla_progression(sb_u_hd, sb_grp, prog_steps),
            "progression_max_t_hw": tvla_progression(sb_u_hw, sb_grp, prog_steps),
        },
    }

    # CPA S-Box (2000 trace).
    _, cpa_cols, _ = load_numeric_csv(OUT_DIR / "sca_sbox_cpa.csv")
    d_known = cpa_cols["d_known"]
    cpa_b_hw = extract_matrix(cpa_cols, "b_hw", n_sb_cyc)
    cpa_b_hd = extract_matrix(cpa_cols, "b_hd", n_sb_cyc)
    cpa_m_hw = extract_matrix(cpa_cols, "m_hw", n_sb_cyc)
    cpa_m_hd = extract_matrix(cpa_cols, "m_hd", n_sb_cyc)
    cpa_u_hw = extract_matrix(cpa_cols, "u_hw", n_sb_cyc)
    cpa_u_hd = extract_matrix(cpa_cols, "u_hd", n_sb_cyc)

    sbox_cpa = {
        "n_traces": int(len(d_known)),
        "secret_key_hex": f"0x{CPA_SECRET_KEY:02X}",
        "model": "HW(AES_SBox(d_known XOR k_guess))",
        "baseline_unmasked_hw": run_cpa_analysis(cpa_b_hw, d_known, CPA_SECRET_KEY),
        "baseline_unmasked_hd": run_cpa_analysis(cpa_b_hd, d_known, CPA_SECRET_KEY),
        "dom_masked_on_hw": run_cpa_analysis(cpa_m_hw, d_known, CPA_SECRET_KEY),
        "dom_masked_on_hd": run_cpa_analysis(cpa_m_hd, d_known, CPA_SECRET_KEY),
        "dom_ctrl_off_hw": run_cpa_analysis(cpa_u_hw, d_known, CPA_SECRET_KEY),
        "dom_ctrl_off_hd": run_cpa_analysis(cpa_u_hd, d_known, CPA_SECRET_KEY),
    }

    # =========================================================================
    # 2. Core key expansion lengkap: TVLA dan korelasi HW Mangard (1000 trace).
    # =========================================================================
    _, ke_b_cols, ke_b_keys = load_numeric_csv(OUT_DIR / "sca_ke_sebelum.csv")
    _, ke_m_cols, ke_m_keys = load_numeric_csv(OUT_DIR / "sca_ke_sesudah_masked.csv")
    _, ke_u_cols, ke_u_keys = load_numeric_csv(OUT_DIR / "sca_ke_sesudah_ctrl.csv")

    ke_grp = ke_b_cols["group"].astype(int)
    cyc_b, cyc_m = 22, 66

    ke_b_hd = extract_matrix(ke_b_cols, "hd", cyc_b)
    ke_b_hw = extract_matrix(ke_b_cols, "hw", cyc_b)
    ke_mi_hd = extract_matrix(ke_m_cols, "hd_int", cyc_m)
    ke_mi_hw = extract_matrix(ke_m_cols, "hw_int", cyc_m)
    ke_mf_hd = extract_matrix(ke_m_cols, "hd_full", cyc_m)
    ke_mf_hw = extract_matrix(ke_m_cols, "hw_full", cyc_m)
    ke_ui_hd = extract_matrix(ke_u_cols, "hd_int", cyc_m)
    ke_ui_hw = extract_matrix(ke_u_cols, "hw_int", cyc_m)

    t_ke_b_hd = welch_t_test(ke_b_hd, ke_grp)
    t_ke_b_hw = welch_t_test(ke_b_hw, ke_grp)
    t_ke_mi_hd = welch_t_test(ke_mi_hd, ke_grp)
    t_ke_mi_hw = welch_t_test(ke_mi_hw, ke_grp)
    t_ke_mf_hd = welch_t_test(ke_mf_hd, ke_grp)
    t_ke_mf_hw = welch_t_test(ke_mf_hw, ke_grp)
    t_ke_ui_hd = welch_t_test(ke_ui_hd, ke_grp)
    t_ke_ui_hw = welch_t_test(ke_ui_hw, ke_grp)

    # Korelasi HW key expansion Mangard pada 500 master key acak.
    rand_idx = np.where(ke_grp == 1)[0]
    hw_subword_r1 = []
    hw_k1 = []
    for idx in rand_idx:
        kbytes = bytes.fromhex(ke_b_keys[idx])
        w3 = kbytes[12:16]
        rot = [w3[1], w3[2], w3[3], w3[0]]
        sub = [aes_sbox(b) for b in rot]
        hw_subword_r1.append(sum(bin(b).count("1") for b in sub))
        rk1 = bytes.fromhex(key_expansion(kbytes)[1])
        hw_k1.append(sum(bin(b).count("1") for b in rk1))
    hw_subword_r1_arr = np.array(hw_subword_r1, dtype=np.float64)
    hw_k1_arr = np.array(hw_k1, dtype=np.float64)

    r_mangard_b_sub = np.abs(pearson_1d(ke_b_hw[rand_idx], hw_subword_r1_arr))
    r_mangard_m_sub = np.abs(pearson_1d(ke_mi_hw[rand_idx], hw_subword_r1_arr))
    r_mangard_u_sub = np.abs(pearson_1d(ke_ui_hw[rand_idx], hw_subword_r1_arr))

    r_mangard_b_k1 = np.abs(pearson_1d(ke_b_hw[rand_idx], hw_k1_arr))
    r_mangard_m_k1 = np.abs(pearson_1d(ke_mi_hw[rand_idx], hw_k1_arr))
    r_mangard_u_k1 = np.abs(pearson_1d(ke_ui_hw[rand_idx], hw_k1_arr))

    keyexp_sca = {
        "n_traces": int(len(ke_grp)),
        "n_fixed": int(np.sum(ke_grp == 0)),
        "n_random": int(np.sum(ke_grp == 1)),
        "fixed_key_hex": "2B7E151628AED2A6ABF7158809CF4F3C",
        "threshold": TVLA_THRESHOLD,
        "sebelum": {
            "cycles": list(range(cyc_b)),
            "t_hd": [round(float(v), 3) for v in t_ke_b_hd],
            "t_hw": [round(float(v), 3) for v in t_ke_b_hw],
            "mean_hd_fixed": [round(float(v), 2) for v in ke_b_hd[ke_grp == 0].mean(axis=0)],
            "mean_hd_random": [round(float(v), 2) for v in ke_b_hd[ke_grp == 1].mean(axis=0)],
            "max_abs_t_hd": round(float(np.max(np.abs(t_ke_b_hd))), 3),
            "max_abs_t_hw": round(float(np.max(np.abs(t_ke_b_hw))), 3),
            "pass_tvla": bool(np.max(np.abs(t_ke_b_hd)) < TVLA_THRESHOLD and np.max(np.abs(t_ke_b_hw)) < TVLA_THRESHOLD),
            "mangard_corr_subword_r1": round(float(r_mangard_b_sub.max()), 4),
            "mangard_corr_k1": round(float(r_mangard_b_k1.max()), 4),
        },
        "sesudah_masked_internal": {
            "cycles": list(range(cyc_m)),
            "t_hd": [round(float(v), 3) for v in t_ke_mi_hd],
            "t_hw": [round(float(v), 3) for v in t_ke_mi_hw],
            "mean_hd_fixed": [round(float(v), 2) for v in ke_mi_hd[ke_grp == 0].mean(axis=0)],
            "mean_hd_random": [round(float(v), 2) for v in ke_mi_hd[ke_grp == 1].mean(axis=0)],
            "max_abs_t_hd": round(float(np.max(np.abs(t_ke_mi_hd))), 3),
            "max_abs_t_hw": round(float(np.max(np.abs(t_ke_mi_hw))), 3),
            "pass_tvla": bool(np.max(np.abs(t_ke_mi_hd)) < TVLA_THRESHOLD and np.max(np.abs(t_ke_mi_hw)) < TVLA_THRESHOLD),
            "mangard_corr_subword_r1": round(float(r_mangard_m_sub.max()), 4),
            "mangard_corr_k1": round(float(r_mangard_m_k1.max()), 4),
        },
        "sesudah_masked_with_recomb": {
            "cycles": list(range(cyc_m)),
            "t_hd": [round(float(v), 3) for v in t_ke_mf_hd],
            "t_hw": [round(float(v), 3) for v in t_ke_mf_hw],
            "max_abs_t_hd": round(float(np.max(np.abs(t_ke_mf_hd))), 3),
            "max_abs_t_hw": round(float(np.max(np.abs(t_ke_mf_hw))), 3),
            "recomb_cycles": [0, 64],
            "note": "Rekombinasi out_key <= sh_a xor sh_b sengaja dilakukan di batas antarmuka UART/7-seg pada cycle 0 (K0) dan cycle 64 (K1). Seluruh komputasi internal (cycle 1..63) tetap terlindungi 2-share.",
        },
        "sesudah_ctrl_unmasked": {
            "cycles": list(range(cyc_m)),
            "t_hd": [round(float(v), 3) for v in t_ke_ui_hd],
            "t_hw": [round(float(v), 3) for v in t_ke_ui_hw],
            "mean_hd_fixed": [round(float(v), 2) for v in ke_ui_hd[ke_grp == 0].mean(axis=0)],
            "mean_hd_random": [round(float(v), 2) for v in ke_ui_hd[ke_grp == 1].mean(axis=0)],
            "max_abs_t_hd": round(float(np.max(np.abs(t_ke_ui_hd))), 3),
            "max_abs_t_hw": round(float(np.max(np.abs(t_ke_ui_hw))), 3),
            "pass_tvla": bool(np.max(np.abs(t_ke_ui_hd)) < TVLA_THRESHOLD and np.max(np.abs(t_ke_ui_hw)) < TVLA_THRESHOLD),
            "mangard_corr_subword_r1": round(float(r_mangard_u_sub.max()), 4),
            "mangard_corr_k1": round(float(r_mangard_u_k1.max()), 4),
        },
    }

    results = {
        "methodology": {
            "simulator": "Questa Altera Starter FPGA Edition 2025.2 (VHDL-2008 non-invasive register probes)",
            "leakage_models": ["Hamming Distance (HD: CMOS bit-toggle count)", "Hamming Weight (HW: active bits)"],
            "tvla_threshold": TVLA_THRESHOLD,
            "sbox_registers_probed": {"baseline_unmasked": 16, "dom_masked_ctrl_plus_pipe": 260},
            "keyexp_registers_probed": {"sebelum": 288, "sesudah_internal_masked": 580, "sesudah_output_recomb": 128},
        },
        "sbox_tvla": sbox_tvla,
        "sbox_cpa": sbox_cpa,
        "keyexp_sca": keyexp_sca,
    }

    out_json = RES_DIR / "sca_results.json"
    out_json.write_text(json.dumps(results, indent=2), encoding="utf-8")

    # =========================================================================
    # 3. Ekspor grafik SVG untuk presentasi dan laporan.
    # =========================================================================
    (RES_DIR / "fig_tvla_sbox.svg").write_text(
        svg_line_chart(
            title="TVLA Welch's t-test pada S-Box (Fixed 0x53 vs Random, N = 2.000 Trace)",
            subtitle="Aktivitas switching register RTL nyata (Hamming Weight) — batas aman ISO/NIST |t| < 4.5",
            xlabel="Siklus Clock (cycle)",
            ylabel="Welch's t-statistic",
            x_values=list(range(n_sb_cyc)),
            series=[
                {"label": "Unmasked Baseline", "y": sbox_tvla["baseline_unmasked"]["t_hw"], "color": "#ef4444", "width": 2.4},
                {"label": "DOM Kontrol (SW8=1 OFF)", "y": sbox_tvla["dom_ctrl_off"]["t_hw"], "color": "#f59e0b", "width": 2.0, "dash": "5,3"},
                {"label": "DOM Masked (SW8=0 ON)", "y": sbox_tvla["dom_masked_on"]["t_hw"], "color": "#10b981", "width": 2.6},
            ],
            hlines=[(4.5, "#38bdf8", "+4.5 threshold"), (-4.5, "#38bdf8", "-4.5 threshold"), (0.0, "#475569", "")],
        ),
        encoding="utf-8",
    )

    (RES_DIR / "fig_cpa_sbox.svg").write_text(
        svg_line_chart(
            title="CPA Attack pada S-Box (256 Hipotesis Kunci, Secret Key = 0x2B, N = 2.000)",
            subtitle="Puncak korelasi Pearson |r| per kandidat kunci (model HW(SBox(d XOR k)))",
            xlabel="Kandidat Byte Kunci (0 .. 255)",
            ylabel="Max |Pearson r|",
            x_values=list(range(256)),
            series=[
                {"label": "Unmasked Baseline (Key 0x2B Rank #1)", "y": sbox_cpa["baseline_unmasked_hw"]["peak_r_all_256"], "color": "#ef4444", "width": 1.6},
                {"label": "DOM Kontrol (SW8=1 OFF)", "y": sbox_cpa["dom_ctrl_off_hw"]["peak_r_all_256"], "color": "#f59e0b", "width": 1.4},
                {"label": "DOM Masked (SW8=0 ON — Terlindungi)", "y": sbox_cpa["dom_masked_on_hw"]["peak_r_all_256"], "color": "#10b981", "width": 2.0},
            ],
            y_min=0.0,
            y_max=1.0,
        ),
        encoding="utf-8",
    )

    (RES_DIR / "fig_tvla_keyexp.svg").write_text(
        svg_line_chart(
            title="TVLA Key Expansion Ronde 1 (Fixed NIST vs Random Keys, N = 1.000 Trace)",
            subtitle="Perbandingan AES-Sesudah Internal Masked (SW8=0) vs Kontrol Unmasked (SW8=1) — Hamming Distance",
            xlabel="Siklus Clock Ronde 1 (0 .. 65)",
            ylabel="Welch's t-statistic",
            x_values=list(range(cyc_m)),
            series=[
                {"label": "AES-Sesudah Kontrol (SW8=1 OFF)", "y": keyexp_sca["sesudah_ctrl_unmasked"]["t_hd"], "color": "#f59e0b", "width": 2.0},
                {"label": "AES-Sesudah DOM Masked Internal (SW8=0 ON)", "y": keyexp_sca["sesudah_masked_internal"]["t_hd"], "color": "#10b981", "width": 2.5},
            ],
            hlines=[(4.5, "#38bdf8", "+4.5 threshold"), (-4.5, "#38bdf8", "-4.5 threshold"), (0.0, "#475569", "")],
        ),
        encoding="utf-8",
    )

    (RES_DIR / "fig_trace_progression.svg").write_text(
        svg_line_chart(
            title="Progresi Kebocoran TVLA (Max |t|) terhadap Jumlah Trace N",
            subtitle="Unmasked cepat melewati threshold 4.5 (<100 trace), DOM Masked tetap datar di bawah 4.5",
            xlabel="Jumlah Trace (N)",
            ylabel="Max |t|",
            x_values=prog_steps,
            series=[
                {"label": "Unmasked Baseline", "y": sbox_tvla["baseline_unmasked"]["progression_max_t_hw"], "color": "#ef4444", "width": 2.4},
                {"label": "DOM Kontrol (SW8=1 OFF)", "y": sbox_tvla["dom_ctrl_off"]["progression_max_t_hw"], "color": "#f59e0b", "width": 2.0, "dash": "5,3"},
                {"label": "DOM Masked (SW8=0 ON)", "y": sbox_tvla["dom_masked_on"]["progression_max_t_hw"], "color": "#10b981", "width": 2.6},
            ],
            hlines=[(4.5, "#38bdf8", "Threshold 4.5")],
            y_min=0.0,
        ),
        encoding="utf-8",
    )

    # Tampilkan ringkasan pada keluaran standar.
    print("=== SCA ANALYSIS SUMMARY ===")
    print(f"[S-Box TVLA, N={sbox_tvla['n_traces']}]")
    for k in ("baseline_unmasked", "dom_ctrl_off", "dom_masked_on"):
        d = sbox_tvla[k]
        print(f"  {k:20s} | max|t|_HD={d['max_abs_t_hd']:7.3f} | max|t|_HW={d['max_abs_t_hw']:7.3f} | PASS={d['pass_tvla']}")
    print(f"\n[S-Box CPA, N={sbox_cpa['n_traces']}, Secret={sbox_cpa['secret_key_hex']}]")
    for k in ("baseline_unmasked_hw", "dom_ctrl_off_hw", "dom_masked_on_hw", "dom_masked_on_hd"):
        d = sbox_cpa[k]
        print(f"  {k:24s} | recovered={d['recovered_key_hex']} | rank={d['correct_key_rank']:3d}/256 | r_key={d['correct_key_peak_r']:.4f} vs r_wrong={d['max_wrong_key_r']:.4f} | MTD={d['mtd_traces']}")
    print(f"\n[Key Expansion TVLA & Mangard HW Corr, N={keyexp_sca['n_traces']}]")
    for k in ("sebelum", "sesudah_ctrl_unmasked", "sesudah_masked_internal"):
        d = keyexp_sca[k]
        print(f"  {k:24s} | max|t|_HD={d['max_abs_t_hd']:7.3f} | max|t|_HW={d['max_abs_t_hw']:7.3f} | PASS={d['pass_tvla']} | r_SubWord={d['mangard_corr_subword_r1']:.4f} | r_K1={d['mangard_corr_k1']:.4f}")
    re = keyexp_sca["sesudah_masked_with_recomb"]
    print(f"  {'sesudah_with_recomb':24s} | max|t|_HD={re['max_abs_t_hd']:7.3f} | max|t|_HW={re['max_abs_t_hw']:7.3f} (spike at boundary cycles {re['recomb_cycles']})")
    print(f"\nSaved JSON & 4 SVG charts in {RES_DIR}")


if __name__ == "__main__":
    main()
