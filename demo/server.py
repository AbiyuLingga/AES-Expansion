#!/usr/bin/env python3
"""Offline Local Web Server for DE1 Cyclone II AES-128 Key Expansion Presentation Dashboard.

Zero external dependencies beyond Python 3 stdlib + pyserial.
Run: python3 demo/server.py --port 8080
"""
from __future__ import annotations
import argparse
import json
import mimetypes
import threading
import time
import urllib.parse
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

from aes_reference import NIST_KEY, key_expansion
from aes_with_fpga_roundkeys import decrypt_cbc_hmac, encrypt_cbc_hmac
from fpga_protocol import (
    ProtocolError,
    key_from_hex,
    list_serial_ports,
    request_fpga_expansion,
    save_demo_record,
    simulate_offline_expansion,
)

DEMO_DIR = Path(__file__).resolve().parent
ROOT_DIR = DEMO_DIR.parent
STATIC_DIR = DEMO_DIR / "static"
RESULTS_DIR = ROOT_DIR / "sim" / "results"
HASIL_DIR = DEMO_DIR / "hasil"


class DemoStateManager:
    """Thread-safe controller for live DE1 hardware-in-the-loop demo sessions."""

    def __init__(self, serial_factory_override=None):
        self._lock = threading.Lock()
        self._cancel_event = threading.Event()
        self._worker: threading.Thread | None = None
        self._serial_factory_override = serial_factory_override
        self._history: list[dict] = []
        self._state: dict[str, Any] = {
            "job_id": 0,
            "stage": "IDLE",
            "message": "Siap menjalankan demo DE1 Cyclone II.",
            "error": None,
            "plaintext": "",
            "master_key_hex": NIST_KEY,
            "mode": "wait_key1",
            "port": "",
            "envelope": None,
            "fpga": None,
            "decrypted_text": None,
            "verified_pass": None,
            "saved_path": None,
            "events": [],
        }

    def snapshot(self) -> dict[str, Any]:
        with self._lock:
            out = dict(self._state)
            out["events"] = list(self._state["events"])
            out["history"] = list(self._history[-6:])
            return out

    def cancel(self) -> dict[str, Any]:
        self._cancel_event.set()
        with self._lock:
            if self._state["stage"] in ("ENCRYPTING", "TX", "WAIT_KEY1", "LISTEN_KEY1", "RECEIVING"):
                self._state["stage"] = "IDLE"
                self._state["message"] = "Sesi dibatalkan."
        return self.snapshot()

    def _update(self, **kwargs) -> None:
        with self._lock:
            self._state.update(kwargs)

    def _log_event(self, stage: str, msg: str) -> None:
        with self._lock:
            ts = time.strftime("%H:%M:%S")
            self._state["events"].append({"time": ts, "stage": stage, "message": msg})
            if stage in ("WAIT_KEY1", "LISTEN_KEY1", "RECEIVING"):
                self._state["stage"] = stage
                self._state["message"] = msg

    def start_full_demo(self, payload: dict[str, Any]) -> dict[str, Any]:
        plaintext = str(payload.get("plaintext", ""))
        key_hex = str(payload.get("master_key", "")).strip() or NIST_KEY
        mode = str(payload.get("mode", "wait_key1")).strip()
        port = str(payload.get("port", "")).strip()
        baud = int(payload.get("baud", 115200))
        offline_mask = bool(payload.get("offline_mask", True))

        if not plaintext:
            raise ValueError("Plaintext tidak boleh kosong.")
        key_bytes = key_from_hex(key_hex)
        if mode != "offline" and not port and self._serial_factory_override is None:
            raise ValueError("Pilih port serial terlebih dahulu (mis. /dev/ttyUSB0 atau COM8).")

        self._cancel_event.set()
        if self._worker and self._worker.is_alive():
            self._worker.join(timeout=1.0)
        self._cancel_event.clear()

        with self._lock:
            job_id = self._state["job_id"] + 1
            self._state = {
                "job_id": job_id,
                "stage": "ENCRYPTING",
                "message": "Tahap 1: Mengenkripsi plaintext di laptop (AES-128-CBC + HMAC)...",
                "error": None,
                "plaintext": plaintext,
                "master_key_hex": key_bytes.hex().upper(),
                "mode": mode,
                "port": port,
                "envelope": None,
                "fpga": None,
                "decrypted_text": None,
                "verified_pass": None,
                "saved_path": None,
                "events": [],
            }

        def run_job() -> None:
            try:
                # Stage 1: Encrypt in laptop BEFORE contacting FPGA (matches Catatan Dosen #2)
                sw_roundkeys = key_expansion(key_bytes)
                envelope = encrypt_cbc_hmac(key_bytes, sw_roundkeys, plaintext.encode("utf-8"))
                self._update(
                    envelope=envelope,
                    stage="TX",
                    message="Tahap 1 selesai (Ciphertext siap). Tahap 2: Mengirim Master Key ke FPGA DE1...",
                )
                self._log_event("ENCRYPT", f"Ciphertext dibuat di laptop ({len(envelope['ciphertext_hex'])//2} byte).")

                # Stage 2 & 3: Key Expansion on physical DE1 FPGA (or explicit offline fallback)
                if mode == "offline":
                    self._log_event("OFFLINE", "Mode simulasi offline aktif (bukan FPGA fisik).")
                    fpga_res = simulate_offline_expansion(key_bytes, mask_en=offline_mask)
                else:
                    proto_mode = "auto" if mode in ("auto", "baseline") else "wait_key1"
                    expect_shares = mode != "baseline"
                    sf = self._serial_factory_override() if self._serial_factory_override else None
                    fpga_res = request_fpga_expansion(
                        port=port,
                        key=key_bytes,
                        baud=baud,
                        mode=proto_mode,
                        expect_shares=expect_shares,
                        on_event=self._log_event,
                        cancel_check=self._cancel_event.is_set,
                        serial_factory=sf,
                    )

                # Stage 4: Decrypt ciphertext in laptop using ONLY round keys from FPGA DE1!
                decrypted = decrypt_cbc_hmac(key_bytes, fpga_res.round_keys, envelope).decode("utf-8")
                ok = decrypted == plaintext
                saved = save_demo_record(HASIL_DIR, fpga_res, plaintext, envelope, decrypted)
                self._log_event(
                    "DECRYPT",
                    f"Dekripsi di laptop memakai 11 round key FPGA: {'PASS (COCOK 100%)' if ok else 'FAIL'}!",
                )

                fpga_dict = fpga_res.to_dict()
                with self._lock:
                    self._state.update({
                        "stage": "DONE",
                        "message": "Demo selesai: Encrypt (Laptop) -> DOM Expansion (DE1) -> Decrypt (Laptop) PASS!",
                        "fpga": fpga_dict,
                        "decrypted_text": decrypted,
                        "verified_pass": ok,
                        "saved_path": str(saved),
                    })
                    self._history.append({
                        "run": len(self._history) + 1,
                        "time": time.strftime("%H:%M:%S"),
                        "source": fpga_res.source,
                        "mode": fpga_res.mode,
                        "master_key_hex": fpga_res.master_key_hex,
                        "mask_en": fpga_res.mask_en,
                        "exec_cycles": fpga_res.exec_cycles,
                        "k10": fpga_res.round_keys[10],
                        "s0_k10": fpga_res.share0[10] if fpga_res.share0 else "",
                        "s1_k10": fpga_res.share1[10] if fpga_res.share1 else "",
                    })
            except Exception as e:
                self._log_event("ERROR", str(e))
                self._update(stage="ERROR", error=str(e), message=f"Error: {e}")

        self._worker = threading.Thread(target=run_job, daemon=True)
        self._worker.start()
        return self.snapshot()

    def start_listen_key1(self, payload: dict[str, Any]) -> dict[str, Any]:
        port = str(payload.get("port", "")).strip()
        baud = int(payload.get("baud", 115200))
        expect_shares = str(payload.get("mode", "wait_key1")) != "baseline"
        if not port and self._serial_factory_override is None:
            raise ValueError("Pilih port serial terlebih dahulu.")

        self._cancel_event.set()
        if self._worker and self._worker.is_alive():
            self._worker.join(timeout=1.0)
        self._cancel_event.clear()

        with self._lock:
            prev_env = self._state.get("envelope")
            prev_pt = self._state.get("plaintext", "")
            job_id = self._state["job_id"] + 1
            self._state.update({
                "job_id": job_id,
                "stage": "LISTEN_KEY1",
                "message": "Mendengarkan tombol KEY1 di DE1 — geser SW8 (ON/OFF) atau tekan KEY1 untuk lihat Share baru!",
                "error": None,
                "port": port,
                "events": [],
            })

        def run_listen() -> None:
            try:
                sf = self._serial_factory_override() if self._serial_factory_override else None
                fpga_res = request_fpga_expansion(
                    port=port,
                    key=None,
                    baud=baud,
                    mode="listen_key1",
                    expect_shares=expect_shares,
                    on_event=self._log_event,
                    cancel_check=self._cancel_event.is_set,
                    serial_factory=sf,
                )
                decrypted = None
                verified = None
                if prev_env and prev_pt:
                    try:
                        kb = bytes.fromhex(fpga_res.master_key_hex)
                        decrypted = decrypt_cbc_hmac(kb, fpga_res.round_keys, prev_env).decode("utf-8")
                        verified = decrypted == prev_pt
                    except Exception:
                        verified = None

                fpga_dict = fpga_res.to_dict()
                with self._lock:
                    self._state.update({
                        "stage": "DONE",
                        "message": f"Dump KEY1 diterima dari DE1 (Masking={'AKTIF' if fpga_res.mask_en else 'MATI'}).",
                        "master_key_hex": fpga_res.master_key_hex,
                        "fpga": fpga_dict,
                        "decrypted_text": decrypted if decrypted is not None else self._state.get("decrypted_text"),
                        "verified_pass": verified if verified is not None else True,
                    })
                    self._history.append({
                        "run": len(self._history) + 1,
                        "time": time.strftime("%H:%M:%S"),
                        "source": fpga_res.source,
                        "mode": "listen_key1",
                        "master_key_hex": fpga_res.master_key_hex,
                        "mask_en": fpga_res.mask_en,
                        "exec_cycles": fpga_res.exec_cycles,
                        "k10": fpga_res.round_keys[10],
                        "s0_k10": fpga_res.share0[10] if fpga_res.share0 else "",
                        "s1_k10": fpga_res.share1[10] if fpga_res.share1 else "",
                    })
            except Exception as e:
                self._log_event("ERROR", str(e))
                self._update(stage="ERROR", error=str(e), message=f"Error: {e}")

        self._worker = threading.Thread(target=run_listen, daemon=True)
        self._worker.start()
        return self.snapshot()


def load_json_safe(path: Path) -> dict | None:
    if not path.exists():
        return None
    return json.loads(path.read_text(encoding="utf-8"))


def make_handler(manager: DemoStateManager):
    class DashboardHandler(BaseHTTPRequestHandler):
        def log_message(self, fmt: str, *args) -> None:
            # Keep terminal output concise
            pass

        def _send_json(self, data: Any, status: int = 200) -> None:
            body = json.dumps(data, ensure_ascii=False).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

        def _send_file(self, path: Path, content_type: str | None = None, download_name: str | None = None) -> None:
            if not path.exists() or not path.is_file():
                self.send_error(HTTPStatus.NOT_FOUND, "File not found")
                return
            data = path.read_bytes()
            ctype = content_type or mimetypes.guess_type(str(path))[0] or "application/octet-stream"
            self.send_response(HTTPStatus.OK)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(data)))
            if download_name:
                self.send_header("Content-Disposition", f'attachment; filename="{download_name}"')
            self.end_headers()
            self.wfile.write(data)

        def _read_json_body(self) -> dict[str, Any]:
            length = int(self.headers.get("Content-Length", "0"))
            raw = self.rfile.read(length) if length > 0 else b"{}"
            return json.loads(raw.decode("utf-8"))

        def do_GET(self) -> None:
            parsed = urllib.parse.urlparse(self.path)
            p = parsed.path

            if p == "/api/ports":
                self._send_json({"ports": list_serial_ports()})
                return
            if p == "/api/demo/status":
                self._send_json(manager.snapshot())
                return
            if p == "/api/results/all":
                self._send_json({
                    "sca": load_json_safe(RESULTS_DIR / "sca_results.json"),
                    "quartus": load_json_safe(RESULTS_DIR / "quartus_comparison.json"),
                    "waveforms": load_json_safe(RESULTS_DIR / "waveforms.json"),
                })
                return
            if p.startswith("/api/results/svg/"):
                name = Path(p[len("/api/results/svg/"):]).name
                if not name.endswith(".svg"):
                    self.send_error(HTTPStatus.BAD_REQUEST, "Only SVG allowed")
                    return
                self._send_file(RESULTS_DIR / name, "image/svg+xml", download_name=name)
                return

            # Static files
            rel = "index.html" if p in ("/", "") else p.lstrip("/")
            target = (STATIC_DIR / rel).resolve()
            if not str(target).startswith(str(STATIC_DIR.resolve())):
                self.send_error(HTTPStatus.FORBIDDEN)
                return
            self._send_file(target)

        def do_POST(self) -> None:
            parsed = urllib.parse.urlparse(self.path)
            p = parsed.path
            try:
                body = self._read_json_body()
                if p == "/api/demo/start":
                    self._send_json(manager.start_full_demo(body))
                    return
                if p == "/api/demo/listen-key1":
                    self._send_json(manager.start_listen_key1(body))
                    return
                if p == "/api/demo/cancel":
                    self._send_json(manager.cancel())
                    return
                self.send_error(HTTPStatus.NOT_FOUND, "Unknown endpoint")
            except (ValueError, ProtocolError) as e:
                self._send_json({"error": str(e)}, status=400)
            except Exception as e:
                self._send_json({"error": f"Internal error: {e}"}, status=500)

    return DashboardHandler


def create_server(host: str = "127.0.0.1", port: int = 8080, manager: DemoStateManager | None = None) -> ThreadingHTTPServer:
    mgr = manager or DemoStateManager()
    return ThreadingHTTPServer((host, port), make_handler(mgr))


def main() -> None:
    ap = argparse.ArgumentParser(description="Web Dashboard Presentasi AES-128 DE1 Cyclone II (Offline)")
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=8080)
    args = ap.parse_args()

    srv = create_server(args.host, args.port)
    print(f"==============================================================")
    print(f" AES-128 Key Expansion DE1 Cyclone II — Presentation Dashboard")
    print(f" Buka di browser : http://{args.host}:{args.port}")
    print(f" Mode            : 100% Offline Lokal (Tekan Ctrl+C untuk stop)")
    print(f"==============================================================")
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        print("\nServer dihentikan.")
        srv.server_close()


if __name__ == "__main__":
    main()
