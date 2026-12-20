#!/usr/bin/env python3
"""Automated unit & integration tests for demo protocol, crypto roundtrip, and HTTP server."""
from __future__ import annotations
import json
import os
import threading
import time
import unittest
import urllib.request
from pathlib import Path

import sys
DEMO_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(DEMO_DIR))

from aes_reference import NIST_KEY, NIST_ROUND_KEYS, SEQ_KEY, SEQ_ROUND_KEYS, key_expansion  # noqa: E402
from aes_with_fpga_roundkeys import decrypt_cbc_hmac, encrypt_cbc_hmac  # noqa: E402
from fpga_protocol import ProtocolError, request_fpga_expansion  # noqa: E402
from server import DemoStateManager, create_server  # noqa: E402


class MockDe1Serial:
    """Simulates Terasic DE1 Cyclone II RS-232 responses for both Sesudah and Sebelum bitstreams."""

    def __init__(self, mask_en: bool = True, baseline: bool = False, corrupt_round: int | None = None,
                 corrupt_share: int | None = None, silent_wait: bool = False):
        self.port = "MOCK_DE1"
        self.mask_en = mask_en
        self.baseline = baseline
        self.corrupt_round = corrupt_round
        self.corrupt_share = corrupt_share
        self.silent_wait = silent_wait
        self._rx_queue: list[bytes] = []
        self.written: list[bytes] = []

    def __enter__(self):
        return self

    def __exit__(self, *args):
        return False

    def reset_input_buffer(self):
        pass

    def flush(self):
        pass

    def enqueue_dump(self, key_hex: str):
        rks = key_expansion(bytes.fromhex(key_hex))
        s0_list, s1_list = [], []
        for i, rk in enumerate(rks):
            rk_out = rk
            if self.corrupt_round == i:
                rk_out = ("00" if rk[:2] != "00" else "FF") + rk[2:]
            self._rx_queue.append(f"K{i:02}:{rk_out}\r\n".encode("ascii"))
            if self.mask_en:
                m = os.urandom(16)
                s0 = m.hex().upper()
                s1 = bytes(a ^ b for a, b in zip(m, bytes.fromhex(rk))).hex().upper()
            else:
                s0 = "00" * 16
                s1 = rk
            if self.corrupt_share == i:
                s0 = ("AA" if s0[:2] != "AA" else "55") + s0[2:]
            s0_list.append(s0)
            s1_list.append(s1)
        if not self.baseline:
            for i, s0 in enumerate(s0_list):
                self._rx_queue.append(f"A{i:02}:{s0}\r\n".encode("ascii"))
            for i, s1 in enumerate(s1_list):
                self._rx_queue.append(f"B{i:02}:{s1}\r\n".encode("ascii"))
            mf = "1" if self.mask_en else "0"
            self._rx_queue.append(f"M:{mf}:0280\r\n".encode("ascii"))

    def write(self, data: bytes):
        self.written.append(data)
        txt = data.decode("ascii").strip()
        cmd, key_hex = txt[0], txt[1:]
        if cmd == "W":
            if not self.silent_wait:
                self._rx_queue.append(b"R:WAIT_KEY1\r\n")
                self.enqueue_dump(key_hex)
        elif cmd == "K":
            self.enqueue_dump(key_hex)

    def readline(self) -> bytes:
        if self._rx_queue:
            return self._rx_queue.pop(0)
        time.sleep(0.05)
        return b""


class TestAesFpgaDemo(unittest.TestCase):
    def test_wait_key1_masked_protocol(self):
        events = []
        res = request_fpga_expansion(
            port="MOCK",
            key=bytes.fromhex(NIST_KEY),
            mode="wait_key1",
            on_event=lambda s, m: events.append(s),
            serial_factory=lambda: MockDe1Serial(mask_en=True),
        )
        self.assertTrue(res.waited_for_key1)
        self.assertTrue(res.round_keys_verified)
        self.assertTrue(res.shares_verified)
        self.assertTrue(res.shares_nonzero)
        self.assertIs(res.mask_en, True)
        self.assertEqual(res.exec_cycles, 640)
        self.assertEqual(res.round_keys, NIST_ROUND_KEYS)
        self.assertIn("WAIT_KEY1", events)

    def test_listen_key1_unmasked_sw8_off(self):
        mock = MockDe1Serial(mask_en=False)
        mock.enqueue_dump(SEQ_KEY)
        res = request_fpga_expansion(
            port="MOCK",
            key=None,
            mode="listen_key1",
            serial_factory=lambda: mock,
        )
        self.assertEqual(res.round_keys, SEQ_ROUND_KEYS)
        self.assertIs(res.mask_en, False)
        self.assertTrue(res.shares_verified)
        self.assertFalse(res.shares_nonzero)

    def test_baseline_k_only_mode(self):
        res = request_fpga_expansion(
            port="MOCK",
            key=bytes.fromhex(NIST_KEY),
            mode="auto",
            expect_shares=False,
            serial_factory=lambda: MockDe1Serial(baseline=True),
        )
        self.assertEqual(res.round_keys, NIST_ROUND_KEYS)
        self.assertEqual(res.share0, [])
        self.assertIsNone(res.mask_en)

    def test_rejects_corrupted_round_key(self):
        with self.assertRaises(ProtocolError):
            request_fpga_expansion(
                port="MOCK",
                key=bytes.fromhex(NIST_KEY),
                mode="auto",
                serial_factory=lambda: MockDe1Serial(corrupt_round=5),
            )

    def test_rejects_corrupted_share(self):
        with self.assertRaises(ProtocolError):
            request_fpga_expansion(
                port="MOCK",
                key=bytes.fromhex(NIST_KEY),
                mode="auto",
                serial_factory=lambda: MockDe1Serial(corrupt_share=3),
            )

    def test_http_server_end_to_end(self):
        mgr = DemoStateManager(serial_factory_override=lambda: (lambda: MockDe1Serial(mask_en=True)))
        srv = create_server("127.0.0.1", 0, manager=mgr)
        port = srv.server_address[1]
        th = threading.Thread(target=srv.serve_forever, daemon=True)
        th.start()
        try:
            base = f"http://127.0.0.1:{port}"
            # Halaman utama HTML.
            with urllib.request.urlopen(f"{base}/") as r:
                self.assertEqual(r.status, 200)
                self.assertIn(b"AES-128 Key Expansion", r.read())

            # API hasil (SCA, Quartus, dan waveform).
            with urllib.request.urlopen(f"{base}/api/results/all") as r:
                data = json.loads(r.read().decode("utf-8"))
                self.assertIsNotNone(data["sca"])
                self.assertIsNotNone(data["quartus"])
                self.assertIsNotNone(data["waveforms"])
                self.assertTrue(data["quartus"]["targets"]["sesudah_de1"]["sta"]["timing_met_50mhz"])
                self.assertTrue(data["quartus"]["targets"]["sesudah_de1"]["sof_exists"])
                self.assertTrue(data["sca"]["sbox_tvla"]["dom_masked_on"]["pass_tvla"])
                self.assertFalse(data["sca"]["sbox_tvla"]["baseline_unmasked"]["pass_tvla"])

            # Rute unduhan SVG.
            with urllib.request.urlopen(f"{base}/api/results/svg/fig_tvla_sbox.svg") as r:
                self.assertEqual(r.status, 200)
                self.assertIn(b"<svg", r.read())

            # Mulai demonstrasi enkripsi, ekspansi di FPGA, lalu dekripsi.
            req = urllib.request.Request(
                f"{base}/api/demo/start",
                data=json.dumps({
                    "plaintext": "Halo Dosen Sisdig ITB - Tes E2E DE1!",
                    "master_key": NIST_KEY,
                    "mode": "wait_key1",
                    "port": "MOCK_DE1",
                }).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            with urllib.request.urlopen(req) as r:
                self.assertEqual(r.status, 200)

            # Tunggu proses selesai.
            st = None
            for _ in range(40):
                with urllib.request.urlopen(f"{base}/api/demo/status") as r:
                    st = json.loads(r.read().decode("utf-8"))
                if st["stage"] in ("DONE", "ERROR"):
                    break
                time.sleep(0.05)

            self.assertEqual(st["stage"], "DONE", msg=st)
            self.assertTrue(st["verified_pass"])
            self.assertEqual(st["decrypted_text"], "Halo Dosen Sisdig ITB - Tes E2E DE1!")
            self.assertEqual(st["fpga"]["exec_cycles"], 640)
            self.assertTrue(st["fpga"]["shares_verified"])
            self.assertTrue(st["fpga"]["shares_nonzero"])
        finally:
            srv.shutdown()
            srv.server_close()


if __name__ == "__main__":
    unittest.main(verbosity=2)
