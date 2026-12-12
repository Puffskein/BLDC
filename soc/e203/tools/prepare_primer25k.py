#!/usr/bin/env python3
"""Seal a freshly built firmware image, or check it before FPGA synthesis.

--prepare is called AFTER a clean, successful firmware build. It is not a
compiler. The manifest detects stale/copied images and subsequent source edits.
"""
import argparse
import hashlib
import json
import re
import struct
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
FW = ROOT / "firmware/base"
DEBUG = FW / "build"
MANIFEST = DEBUG / "primer25k_firmware.json"
ITCM_BYTES = 16384


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def source_hashes():
    paths = list((FW / "src").rglob("*"))
    paths += [ROOT / "tools/build_firmware.py", FW / "build_linux.sh", Path(__file__).resolve()]
    return {p.relative_to(ROOT).as_posix(): digest(p)
            for p in sorted(set(paths)) if p.is_file()}


def validate_contract():
    board = (FW / "src/bsp/hbird-e200/env/board.h").read_text(encoding="utf-8")
    if not re.search(r"^#define\s+SYSTEM_CLK_FREQ\s+18000000\s*$", board, re.MULTILINE):
        raise ValueError("Expected an 18 MHz CPU; review clocks and UART divisor.")
    cfg = (ROOT / "rtl/core/config.v").read_text(encoding="utf-8")
    if not re.search(r"^`define\s+E203_CFG_ITCM_ADDR_WIDTH\s+14\s*$", cfg, re.MULTILINE):
        raise ValueError("Expected 16 KiB ITCM; review firmware image sizing.")


def image_bytes():
    binary = (DEBUG / "e203_bldc_base.bin").read_bytes()
    elf = (DEBUG / "e203_bldc_base.elf").read_bytes()
    if len(elf) < 52 or elf[:6] != b"\x7fELF\x01\x01":
        raise ValueError("Expected little-endian ELF32 firmware")
    if struct.unpack_from("<H", elf, 18)[0] != 243:
        raise ValueError("ELF is not RISC-V")
    entry = struct.unpack_from("<I", elf, 24)[0]
    if not (0x80000000 <= entry < 0x80000000 + ITCM_BYTES):
        raise ValueError(f"ELF entry {entry:#x} is outside ITCM")
    if not 0 < len(binary) <= ITCM_BYTES:
        raise ValueError(f"Firmware is {len(binary)} bytes; ITCM limit is {ITCM_BYTES}")
    return binary


def padded_hex(binary):
    data = binary.ljust(ITCM_BYTES, b"\0")
    return "".join(data[i:i+8][::-1].hex() + "\n" for i in range(0, len(data), 8))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["prepare", "check"], nargs="?")
    parser.add_argument("--prepare", action="store_true")
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    prepare = args.prepare or args.action == "prepare"
    if prepare and (args.check or args.action == "check"):
        parser.error("Choose prepare or check")
    validate_contract()
    binary = image_bytes()
    expected_hex = padded_hex(binary)
    if prepare:
        (DEBUG / "ram.hex").write_text(expected_hex, encoding="ascii", newline="\n")
        manifest = {"board": "Tang Primer 25K", "cpu_hz": 18000000,
                    "rtc_hz": 35156.25, "firmware_bytes": len(binary),
                    "sources": source_hashes(),
                    "artifacts": {name: digest(DEBUG / name) for name in
                                  ("e203_bldc_base.elf", "e203_bldc_base.bin", "ram.hex")}}
        MANIFEST.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    else:
        manifest = json.loads(MANIFEST.read_text(encoding="utf-8"))
        if manifest.get("sources") != source_hashes():
            raise ValueError("Firmware sources/build rules changed. Rebuild with tools/build_firmware.py.")
        for name in ("e203_bldc_base.elf", "e203_bldc_base.bin", "ram.hex"):
            if manifest.get("artifacts", {}).get(name) != digest(DEBUG / name):
                raise ValueError(f"Firmware artifact changed: {name}. Rebuild with tools/build_firmware.py.")
        if (DEBUG / "ram.hex").read_text(encoding="ascii") != expected_hex:
            raise ValueError("ram.hex does not match the padded firmware binary")
    print(f"FIRMWARE CHECK PASS: {len(binary)} bytes, 2048 x 64-bit ITCM words, CPU 18 MHz")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError) as exc:
        print(f"FIRMWARE CHECK FAILED: {exc}\nRun: python3 tools/build_firmware.py",
              file=sys.stderr)
        sys.exit(1)
