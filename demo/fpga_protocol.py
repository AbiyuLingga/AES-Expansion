#!/usr/bin/env python3
"""Unified RS-232 UART protocol driver for Terasic DE1 Cyclone II AES-128 Key Expansion.

Supports:
  - AES-Sesudah upgraded protocol:
      PC -> FPGA: W<32hex>\n (wait physical KEY1 press) or K<32hex>\n (auto-execute)
      FPGA -> PC: [R:WAIT_KEY1\r\n] -> K00..K10, A00..A10 (Share 0), B00..B10 (Share 1), M:<mask>:<cyc>
  - AES-Sebelum baseline protocol:
      PC -> FPGA: K<32hex>\n
      FPGA -> PC: K00..K10
  - Listen-only mode (for physical KEY1 re-presses on DE1 to inspect fresh LFSR shares / SW8 toggle).
"""
from __future__ import annotations
import csv
import json
import re
import time
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path
from typing import Callable

from aes_reference import key_expansion

RE_KEY_LINE = re.compile(r"^([KAB])(\d\d):([0-9A-Fa-f]{32})$")
RE_META_LINE = re.compile(r"^M:([01]):([0-9A-Fa-f]{4})$")
RE_WAIT_LINE = re.compile(r"^R:WAIT_KEY1$")


class ProtocolError(RuntimeError):
    """Raised on serial framing, timeout, or FPGA key verification failure."""


def key_from_hex(value: str) -> bytes:
    cleaned = value.strip().replace(" ", "")
    if not re.fullmatch(r"[0-9a-fA-F]{32}", cleaned):
        raise ValueError("Master key AES-128 harus tepat 32 digit heksadesimal (0-9, A-F).")
    return bytes.fromhex(cleaned)


def list_serial_ports() -> list[dict]:
    try:
        from serial.tools import list_ports
    except ImportError:
        return []
    out = []
    for p in list_ports.comports():
        desc = p.description or ""
        hwid = p.hwid or ""
        # Skip dummy Linux motherboard ttyS* placeholders with no hardware attached
        if p.device.startswith("/dev/ttyS") and (desc == "n/a" or hwid == "n/a"):
            continue
        out.append({
            "device": p.device,
            "description": desc,
            "hwid": hwid,
        })
    # Sort USB serial adapters (ttyUSB, COM) to top
    out.sort(key=lambda x: (0 if ("ttyUSB" in x["device"] or x["device"].upper().startswith("COM")) else 1, x["device"]))
    return out


@dataclass
class FpgaExpansionResult:
    source: str
    mode: str
    master_key_hex: str
    round_keys: list[str]
    share0: list[str] = field(default_factory=list)
    share1: list[str] = field(default_factory=list)
    mask_en: bool | None = None
    exec_cycles: int | None = None
    exec_time_us: float | None = None
    waited_for_key1: bool = False
    round_keys_verified: bool = False
    shares_verified: bool | None = None
    shares_nonzero: bool | None = None
    elapsed_ms: float = 0.0
    raw_log: list[str] = field(default_factory=list)

    def to_dict(self) -> dict:
        return {
            "source": self.source,
            "mode": self.mode,
            "master_key_hex": self.master_key_hex,
            "round_keys": self.round_keys,
            "share0": self.share0,
            "share1": self.share1,
            "mask_en": self.mask_en,
            "exec_cycles": self.exec_cycles,
            "exec_time_us": self.exec_time_us,
            "waited_for_key1": self.waited_for_key1,
            "round_keys_verified": self.round_keys_verified,
            "shares_verified": self.shares_verified,
            "shares_nonzero": self.shares_nonzero,
            "elapsed_ms": round(self.elapsed_ms, 1),
            "raw_log": self.raw_log,
        }


def _read_fpga_stream(
    dev,
    expected_key: bytes | None,
    mode: str,
    expect_shares: bool,
    wait_key1_timeout: float,
    dump_timeout: float,
    on_event: Callable[[str, str], None] | None,
    cancel_check: Callable[[], bool] | None,
) -> FpgaExpansionResult:
    """Core protocol parser operating on any Serial-compatible stream."""
    t0 = time.monotonic()
    k_map: dict[int, str] = {}
    a_map: dict[int, str] = {}
    b_map: dict[int, str] = {}
    mask_en: bool | None = None
    exec_cycles: int | None = None
    waited_key1 = False
    raw_log: list[str] = []

    def emit(stage: str, msg: str) -> None:
        raw_log.append(f"[{stage}] {msg}")
        if on_event:
            on_event(stage, msg)

    if mode == "wait_key1":
        deadline = time.monotonic() + wait_key1_timeout
        ack_deadline = time.monotonic() + 4.0
    elif mode == "listen_key1":
        deadline = time.monotonic() + wait_key1_timeout
        ack_deadline = None
    else:
        deadline = time.monotonic() + dump_timeout
        ack_deadline = None

    got_k10_at: float | None = None

    while time.monotonic() < deadline:
        if cancel_check and cancel_check():
            raise ProtocolError("Dibatalkan oleh pengguna.")

        if mode == "wait_key1" and not waited_key1 and ack_deadline and time.monotonic() > ack_deadline and not k_map:
            raise ProtocolError(
                "FPGA tidak membalas R:WAIT_KEY1 dalam 4 detik. "
                "Pastikan bitstream AES-Sesudah (versi upgrade) ter-flash di DE1, kabel RS-232 DB9 tersambung, dan tekan KEY0 jika macet."
            )

        raw = dev.readline()
        if not raw:
            # If baseline bitstream (no A/B/M lines) finished K10 and stayed quiet > 0.35s, finish gracefully
            if len(k_map) == 11 and not expect_shares and got_k10_at and (time.monotonic() - got_k10_at) > 0.35:
                break
            if len(k_map) == 11 and len(a_map) == 0 and got_k10_at and (time.monotonic() - got_k10_at) > 0.6:
                break
            continue

        text = raw.decode("ascii", errors="replace").strip()
        if not text:
            continue

        if RE_WAIT_LINE.fullmatch(text):
            waited_key1 = True
            emit("WAIT_KEY1", "FPGA menerima key! LEDG3 menyala & LEDG0 berkedip — silakan tekan tombol KEY1 di DE1.")
            continue

        mk = RE_KEY_LINE.fullmatch(text)
        if mk:
            kind, r_str, val = mk.group(1), mk.group(2), mk.group(3).upper()
            r_idx = int(r_str)
            if r_idx > 10:
                continue
            if kind == "K":
                if not k_map:
                    emit("RECEIVING", "Menerima Round Keys & Shares dari FPGA DE1...")
                k_map[r_idx] = val
                if r_idx == 10:
                    got_k10_at = time.monotonic()
            elif kind == "A":
                a_map[r_idx] = val
            elif kind == "B":
                b_map[r_idx] = val
            continue

        mm = RE_META_LINE.fullmatch(text)
        if mm:
            mask_en = mm.group(1) == "1"
            exec_cycles = int(mm.group(2), 16)
            emit("META", f"Telemetri DE1: MASK={'ON' if mask_en else 'OFF'}, Cycles={exec_cycles} ({exec_cycles/50.0:.2f} us @ 50MHz)")
            if len(k_map) == 11:
                break
            continue

        emit("RX_OTHER", repr(text))

    if len(k_map) != 11:
        raise ProtocolError(
            f"Timeout: hanya menerima {len(k_map)}/11 round key dari FPGA. "
            "Cek port serial, baud 115200, kabel USB-to-RS232 DB9, dan bitstream DE1."
        )

    round_keys = [k_map[i] for i in range(11)]
    master_hex = expected_key.hex().upper() if expected_key else round_keys[0]
    ref_keys = key_expansion(bytes.fromhex(master_hex))

    if round_keys != ref_keys:
        bad = [f"K{i:02}" for i in range(11) if round_keys[i] != ref_keys[i]]
        raise ProtocolError(f"Round key FPGA tidak cocok dengan referensi FIPS 197 pada: {', '.join(bad)}.")

    share0 = [a_map[i] for i in range(11)] if len(a_map) == 11 else []
    share1 = [b_map[i] for i in range(11)] if len(b_map) == 11 else []
    shares_verified: bool | None = None
    shares_nonzero: bool | None = None

    if share0 and share1:
        shares_verified = all(
            (int(share0[i], 16) ^ int(share1[i], 16)) == int(round_keys[i], 16)
            for i in range(11)
        )
        if not shares_verified:
            raise ProtocolError("Verifikasi integritas masking GAGAL: Share 0 XOR Share 1 != Round Key!")
        shares_nonzero = any(int(s, 16) != 0 for s in share0)

    elapsed_ms = (time.monotonic() - t0) * 1000.0
    return FpgaExpansionResult(
        source=getattr(dev, "port", "MOCK_SERIAL") or "SERIAL",
        mode=mode,
        master_key_hex=master_hex,
        round_keys=round_keys,
        share0=share0,
        share1=share1,
        mask_en=mask_en,
        exec_cycles=exec_cycles,
        exec_time_us=round(exec_cycles / 50.0, 2) if exec_cycles is not None else None,
        waited_for_key1=waited_key1,
        round_keys_verified=True,
        shares_verified=shares_verified,
        shares_nonzero=shares_nonzero,
        elapsed_ms=elapsed_ms,
        raw_log=raw_log,
    )


def request_fpga_expansion(
    port: str,
    key: bytes | None,
    baud: int = 115200,
    mode: str = "wait_key1",
    expect_shares: bool = True,
    wait_key1_timeout: float = 120.0,
    dump_timeout: float = 15.0,
    on_event: Callable[[str, str], None] | None = None,
    cancel_check: Callable[[], bool] | None = None,
    serial_factory=None,
) -> FpgaExpansionResult:
    """Open serial port, optionally send W/K command, and read verified FPGA expansion result."""
    if serial_factory is None:
        try:
            import serial
        except ImportError as e:
            raise ProtocolError("PySerial belum terinstal: pip install pyserial") from e
        serial_factory = lambda: serial.Serial(
            port, baud, timeout=0.25, rtscts=False, xonxoff=False, dsrdtr=False
        )

    try:
        with serial_factory() as dev:
            if hasattr(dev, "reset_input_buffer"):
                dev.reset_input_buffer()
            if mode in ("wait_key1", "auto"):
                if key is None:
                    raise ValueError("Master key wajib diberikan untuk mode wait_key1/auto.")
                prefix = b"W" if mode == "wait_key1" else b"K"
                cmd = prefix + key.hex().upper().encode("ascii") + b"\n"
                if on_event:
                    on_event("TX", f"Mengirim ke {port} @ {baud}: {cmd.decode('ascii').strip()}")
                dev.write(cmd)
                if hasattr(dev, "flush"):
                    dev.flush()
            elif mode == "listen_key1":
                if on_event:
                    on_event("LISTEN_KEY1", f"Mendengarkan {port} @ {baud} — tekan tombol KEY1 pada board DE1 sekarang.")
            else:
                raise ValueError(f"Mode tidak dikenal: {mode}")

            res = _read_fpga_stream(
                dev=dev,
                expected_key=key,
                mode=mode,
                expect_shares=expect_shares,
                wait_key1_timeout=wait_key1_timeout,
                dump_timeout=dump_timeout,
                on_event=on_event,
                cancel_check=cancel_check,
            )
            res.source = f"FPGA_{port}"
            return res
    except ProtocolError:
        raise
    except Exception as e:
        raise ProtocolError(
            f"Gagal komunikasi serial pada {port}: {e}. "
            "Cek izin port (/dev/ttyUSB* / group dialout), driver CH340/FTDI, dan pastikan tidak dipakai aplikasi lain."
        ) from e


def simulate_offline_expansion(key: bytes, mask_en: bool = True) -> FpgaExpansionResult:
    """Software-only emergency fallback (clearly labeled as NOT physical FPGA)."""
    import os
    rk = key_expansion(key)
    s0, s1 = [], []
    for k_hex in rk:
        if mask_en:
            m = os.urandom(16)
            k_b = bytes.fromhex(k_hex)
            s0.append(m.hex().upper())
            s1.append(bytes(a ^ b for a, b in zip(m, k_b)).hex().upper())
        else:
            s0.append("00" * 16)
            s1.append(k_hex)
    return FpgaExpansionResult(
        source="SIMULASI_OFFLINE_BUKAN_FPGA",
        mode="offline_sim",
        master_key_hex=key.hex().upper(),
        round_keys=rk,
        share0=s0,
        share1=s1,
        mask_en=mask_en,
        exec_cycles=640,
        exec_time_us=12.80,
        waited_for_key1=False,
        round_keys_verified=True,
        shares_verified=True,
        shares_nonzero=mask_en,
        elapsed_ms=0.5,
        raw_log=["[OFFLINE] Simulasi software (bukan bukti eksekusi FPGA fisik)."],
    )


def save_demo_record(
    folder: Path,
    fpga_res: FpgaExpansionResult,
    plaintext: str,
    envelope: dict,
    decrypted_text: str,
) -> Path:
    folder.mkdir(parents=True, exist_ok=True)
    stamp = datetime.now().strftime("%Y-%m-%d_%H-%M-%S_%f")
    status = "PASS" if plaintext == decrypted_text else "FAIL"

    csv_rk = folder / "hasil_roundkeys.csv"
    new_rk = not csv_rk.exists()
    with csv_rk.open("a", newline="", encoding="utf-8-sig") as f:
        w = csv.writer(f)
        if new_rk:
            w.writerow(["waktu", "sumber", "mode", "mask_en", "cycles", "master_key_hex", "round", "roundkey", "share0", "share1"])
        for i, rk in enumerate(fpga_res.round_keys):
            s0 = fpga_res.share0[i] if i < len(fpga_res.share0) else ""
            s1 = fpga_res.share1[i] if i < len(fpga_res.share1) else ""
            w.writerow([stamp, fpga_res.source, fpga_res.mode, fpga_res.mask_en, fpga_res.exec_cycles,
                        fpga_res.master_key_hex, f"K{i:02}", rk, s0, s1])

    csv_hist = folder / "riwayat_enkripsi.csv"
    new_h = not csv_hist.exists()
    with csv_hist.open("a", newline="", encoding="utf-8-sig") as f:
        w = csv.writer(f)
        if new_h:
            w.writerow(["waktu", "sumber", "mask_en", "cycles", "plaintext", "iv_hex", "ciphertext_hex", "tag_hex", "decrypted_text", "status"])
        w.writerow([stamp, fpga_res.source, fpga_res.mask_en, fpga_res.exec_cycles,
                    plaintext, envelope["iv_hex"], envelope["ciphertext_hex"], envelope["tag_hex"], decrypted_text, status])

    json_file = folder / f"demo_fpga_{stamp}.json"
    json_file.write_text(
        json.dumps({
            "waktu": stamp,
            "status": status,
            "fpga": fpga_res.to_dict(),
            "plaintext": plaintext,
            "envelope": envelope,
            "decrypted_text": decrypted_text,
        }, indent=2, ensure_ascii=False),
        encoding="utf-8",
    )
    return json_file
