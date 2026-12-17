#!/usr/bin/env python3
"""Upgraded CLI for DE1 Cyclone II AES-128 Key Expansion (Masked & Baseline).

Matches lecturer workflow:
  1. Input plaintext & master key on laptop -> Encrypt in Python (AES-128-CBC + HMAC)
  2. Send master key to DE1 FPGA (W<32hex> waits for physical KEY1 press, or K<32hex> auto)
  3. Receive K00..K10 + Share 0 (A00..A10) + Share 1 (B00..B10) + Telemetry (M:<mask>:<cyc>)
  4. Decrypt ciphertext in Python using ONLY round keys received from FPGA DE1!
"""
from __future__ import annotations
import argparse
import os
import sys
from pathlib import Path

from aes_reference import NIST_KEY, NIST_ROUND_KEYS, SEQ_KEY, SEQ_ROUND_KEYS, key_expansion
from aes_with_fpga_roundkeys import decrypt_block, decrypt_cbc_hmac, encrypt_block, encrypt_cbc_hmac
from fpga_protocol import (
    key_from_hex,
    list_serial_ports,
    request_fpga_expansion,
    save_demo_record,
    simulate_offline_expansion,
)


def self_test() -> None:
    assert key_expansion(bytes.fromhex(NIST_KEY)) == NIST_ROUND_KEYS
    assert key_expansion(bytes.fromhex(SEQ_KEY)) == SEQ_ROUND_KEYS
    p = bytes.fromhex("3243F6A8885A308D313198A2E0370734")
    c = encrypt_block(p, NIST_ROUND_KEYS)
    assert c.hex().upper() == "3925841D02DC09FBDC118597196A0B32"
    assert decrypt_block(c, NIST_ROUND_KEYS) == p
    for _ in range(20):
        rk = os.urandom(16)
        sched = key_expansion(rk)
        msg = os.urandom(16)
        assert decrypt_block(encrypt_block(msg, sched), sched) == msg
    env = encrypt_cbc_hmac(bytes.fromhex(NIST_KEY), NIST_ROUND_KEYS, b"Uji AES-128 DE1 DOM Masked")
    assert decrypt_cbc_hmac(bytes.fromhex(NIST_KEY), NIST_ROUND_KEYS, env) == b"Uji AES-128 DE1 DOM Masked"
    print("SELFTEST PASS: FIPS 197 key schedule, AES-128 block vectors, 20 random blocks, CBC+HMAC.")


def main() -> int:
    ap = argparse.ArgumentParser(description="CLI Demo DE1 Cyclone II AES-128 DOM Masked Key Expansion")
    ap.add_argument("--port", help="Serial port (mis. /dev/ttyUSB0 atau COM8)")
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--key", "--master-key", dest="key", help="Master key 32 hex (default NIST)")
    ap.add_argument("--text", "--plaintext", dest="text", help="Plaintext UTF-8")
    ap.add_argument("--auto", action="store_true", help="Gunakan mode K (langsung eksekusi tanpa tunggu KEY1)")
    ap.add_argument("--listen-key1", action="store_true", help="Dengarkan penekanan ulang tombol KEY1 di DE1")
    ap.add_argument("--baseline", action="store_true", help="Target bitstream AES-Sebelum (hanya K00..K10)")
    ap.add_argument("--offline", action="store_true", help="Mode simulasi offline (BUKAN FPGA fisik)")
    ap.add_argument("--output", default=str(Path(__file__).resolve().parent / "hasil"))
    ap.add_argument("--list", action="store_true", help="Tampilkan serial port yang tersedia")
    ap.add_argument("--selftest", action="store_true", help="Uji mandiri algoritma AES Python")
    args = ap.parse_args()

    if args.list:
        ports = list_serial_ports()
        if not ports:
            print("Tidak ada port serial terdeteksi.")
        for p in ports:
            print(f"  {p['device']:16s} | {p['description']} ({p['hwid']})")
        return 0

    if args.selftest:
        self_test()
        return 0

    if args.listen_key1:
        if not args.port:
            print("Error: --listen-key1 memerlukan --port", file=sys.stderr)
            return 1
        res = request_fpga_expansion(
            port=args.port,
            key=None,
            baud=args.baud,
            mode="listen_key1",
            expect_shares=not args.baseline,
            on_event=lambda s, m: print(f"[{s}] {m}"),
        )
        print(f"\n=== KEY1 DUMP DITERIMA ({res.source}) ===")
        print(f"Master Key : {res.master_key_hex}")
        print(f"Masking    : {'AKTIF (SW8=0)' if res.mask_en else ('MATI (SW8=1)' if res.mask_en is False else 'N/A')}")
        if res.exec_cycles is not None:
            print(f"Exec Time  : {res.exec_cycles} clock ({res.exec_time_us:.2f} us @ 50 MHz)")
        for i in range(11):
            s0 = res.share0[i] if res.share0 else "-"
            s1 = res.share1[i] if res.share1 else "-"
            print(f"  K{i:02}: {res.round_keys[i]} | A: {s0[:8]}.. | B: {s1[:8]}..")
        return 0

    key_hex = args.key if args.key is not None else (input("Master Key AES-128 (32 hex, kosong=NIST): ").strip() or NIST_KEY)
    plaintext = args.text if args.text is not None else input("Plaintext UTF-8: ")
    key_bytes = key_from_hex(key_hex)

    # Stage 1: Encrypt in laptop
    sw_keys = key_expansion(key_bytes)
    envelope = encrypt_cbc_hmac(key_bytes, sw_keys, plaintext.encode("utf-8"))
    print("\n[STAGE 1] ENKRIPSI DI LAPTOP (AES-128-CBC + HMAC-SHA256)")
    print("  Plaintext  :", plaintext)
    print("  IV (hex)   :", envelope["iv_hex"])
    print("  Ciphertext :", envelope["ciphertext_hex"])
    print("  HMAC Tag   :", envelope["tag_hex"])

    # Stage 2 & 3: Key Expansion on FPGA DE1
    if args.offline:
        print("\n*** MODE SIMULASI OFFLINE (BUKAN BUKTI FPGA FISIK) ***")
        fpga_res = simulate_offline_expansion(key_bytes, mask_en=True)
    else:
        port = args.port
        if not port:
            for p in list_serial_ports():
                print(f"  {p['device']} - {p['description']}")
            port = input("Masukkan port serial (mis. /dev/ttyUSB0 atau COM8): ").strip()
        mode = "auto" if (args.auto or args.baseline) else "wait_key1"
        print(f"\n[STAGE 2-3] HARDWARE KEY EXPANSION DI FPGA DE1 ({port}, mode={mode})")
        fpga_res = request_fpga_expansion(
            port=port,
            key=key_bytes,
            baud=args.baud,
            mode=mode,
            expect_shares=not args.baseline,
            on_event=lambda s, m: print(f"  [{s}] {m}"),
        )

    print("\n  Ringkasan Round Keys & Shares dari FPGA:")
    print(f"  Masking Status : {'AKTIF (LEDR0 ON)' if fpga_res.mask_en else ('MATI (LEDR0 OFF)' if fpga_res.mask_en is False else 'Baseline')}")
    if fpga_res.exec_cycles is not None:
        print(f"  Clock Cycles   : {fpga_res.exec_cycles} clk ({fpga_res.exec_time_us:.2f} us @ 50 MHz)")
    if fpga_res.shares_verified is not None:
        print(f"  A XOR B == K   : {'11/11 PASS' if fpga_res.shares_verified else 'FAIL'} (Share0 non-zero: {fpga_res.shares_nonzero})")
    for i in range(11):
        s0 = fpga_res.share0[i] if fpga_res.share0 else "-"
        s1 = fpga_res.share1[i] if fpga_res.share1 else "-"
        print(f"    K{i:02}: {fpga_res.round_keys[i]} | S0: {s0[:8]}.. | S1: {s1[:8]}..")

    # Stage 4: Decrypt in laptop using ONLY FPGA round keys
    decrypted = decrypt_cbc_hmac(key_bytes, fpga_res.round_keys, envelope).decode("utf-8")
    ok = decrypted == plaintext
    print("\n[STAGE 4] DEKRIPSI DI LAPTOP (HANYA MEMAKAI ROUND KEY FPGA)")
    print("  Hasil Dekripsi :", decrypted)
    print("  VERIFIKASI     :", "PASS (COCOK 100%)" if ok else "FAIL")

    saved = save_demo_record(Path(args.output), fpga_res, plaintext, envelope, decrypted)
    print("  Log disimpan   :", saved)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
