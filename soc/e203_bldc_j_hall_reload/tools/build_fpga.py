#!/usr/bin/env python3
"""Run a fresh Gowin build in an ASCII directory; copy products back for review."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def copy_product(source, destination):
    # Gowin marks bitstreams read-only; allow repeat builds to replace them.
    destination = Path(destination)
    if destination.exists():
        destination.chmod(destination.stat().st_mode | stat.S_IWRITE)
    shutil.copyfile(source, destination)
    return str(destination)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gw-sh", required=True)
    args = parser.parse_args()
    subprocess.run([sys.executable, str(ROOT / "tools/prepare_primer25k.py"), "--check"], check=True, input=b"")
    stage = Path(tempfile.mkdtemp(prefix="ec_fpga_", dir=os.environ.get("BLDC_BUILD_ROOT"))).resolve()
    if not str(stage).isascii():
        parser.error("Set BLDC_BUILD_ROOT to an existing ASCII directory")
    for folder in ("rtl", "firmware", "gowin_prj", "tools"):
        shutil.copytree(ROOT / folder, stage / folder, ignore=shutil.ignore_patterns("impl", "__pycache__"))
    report = ROOT / "verification/fpga"
    report.mkdir(parents=True, exist_ok=True)
    inputs = {p.relative_to(ROOT).as_posix():hashlib.sha256(p.read_bytes()).hexdigest()
              for folder in ("rtl", "gowin_prj") for p in sorted((ROOT/folder).rglob("*"))
              if p.is_file() and not "impl" in p.relative_to(ROOT).parts and p.suffix not in (".user",".ps1")}
    inputs["firmware/base/build/ram.hex"] = hashlib.sha256((ROOT/"firmware/base/build/ram.hex").read_bytes()).hexdigest()
    summary = {"status": "RUNNING","inputs":inputs, "scope": "F | E203 + K103 BLDC | verify actual top and pin report", "stage": "fresh temporary copy"}
    target = report / "summary.json"
    target.write_text(json.dumps(summary, indent=2), encoding="utf-8")
    env = os.environ.copy()
    env["PYTHON_FOR_BUILD"] = sys.executable
    env["PATH"] = str(Path(sys.executable).parent) + os.pathsep + env.get("PATH", "")
    try:
        result = subprocess.run([args.gw_sh, "build_primer25k.tcl"], cwd=stage / "gowin_prj",
                                env=env, input=b"", capture_output=True, timeout=2700)
        (report / "console.log").write_text((result.stdout + result.stderr).decode("utf-8", errors="replace"), encoding="utf-8")
        products = stage / "gowin_prj/impl"
        bitstream = products / "pnr/e203_bldc_soc.fs"
        summary.update(exit_code=result.returncode, status="BUILT" if result.returncode == 0 and bitstream.is_file() else "FAIL",
                       timing_review="REQUIRED: geometry, CDC and timing review before any board use")
        if products.is_dir():
            # Only publish products of this fresh build, not stale files from an earlier build.
            shutil.copytree(products, report / "impl", dirs_exist_ok=True,
                            copy_function=copy_product)
        if bitstream.is_file():
            summary["bitstream_sha256"] = hashlib.sha256(bitstream.read_bytes()).hexdigest()
        if summary["status"] == "FAIL":
            raise RuntimeError("Gowin failed; see verification/fpga/console.log")
        print("BUILD COMPLETE: verification/fpga/impl; review timing and pins before programming")
    except Exception as exc:
        summary.update(status="FAIL", error=str(exc))
        raise
    finally:
        target.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
