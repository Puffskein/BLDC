#!/usr/bin/env python3
"""Check this extracted BLDC125 package or build it with the installed Gowin CLI."""
import argparse
import hashlib
from pathlib import Path
import shutil
import subprocess
import sys
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parent
PROJECT = ROOT / "gowin_prj/e203_bldc_soc.gprj"


def run(script, *args):
    return subprocess.run([sys.executable, "-B", str(ROOT / script), *args], cwd=ROOT).returncode


def preflight():
    print("Internal GPIO diagnostics. CPU 20 MHz, motor 100 MHz. UART target 115200 baud. Do not program a board.", flush=True)
    if not PROJECT.is_file():
        raise SystemExit("Extract the entire archive before running. Missing: " + str(PROJECT))
    items = ET.parse(PROJECT).find("FileList")
    paths = [(PROJECT.parent / e.attrib["path"]).resolve().relative_to(ROOT).as_posix()
             for e in items if e.get("enable") == "1"]
    listed = [p for p in paths if p.startswith("rtl/") and p.endswith((".v", ".sv"))]
    required = {"gowin_prj/primer25k.cst", "gowin_prj/primer25k.sdc"}
    if len(listed) != 156 or len(paths) != 158 or len(set(paths)) != 158 or set(paths) != set(listed) | required:
        raise SystemExit("Unexpected file set in " + PROJECT.name)
    for name in [*paths, "rtl/bldc/bldc_defs.svh", "firmware/base/build/ram.hex"]:
        if not (ROOT / name).is_file():
            raise SystemExit("Missing project dependency: " + name)
    print("GPRJ OK: 156 RTL + CST + SDC. Header and ITCM image present.", flush=True)
    for script, options in (("tools/prepare_primer25k.py", ["--check"]), ("tools/cdc_sdc.py", [])):
        if run(script, *options):
            raise SystemExit("Preflight failed: " + script)
    changed = []
    entries = (ROOT / "SHA256SUMS").read_text(encoding="utf-8").splitlines()
    for line in entries:
        expected, name = line.split("  ", 1)
        path = ROOT / name
        if not path.is_file() or hashlib.sha256(path.read_bytes()).hexdigest() != expected:
            changed.append(name)
    if changed:
        print("Files changed since packaging:", *changed, sep="\n  ")
    else:
        print(f"Package file hashes OK ({len(entries)} files).", flush=True)
    return changed


def find_shell(spec):
    if spec:
        found = shutil.which(str(Path(spec).expanduser()))
        if found:
            return str(Path(found).absolute())
        raise SystemExit("Cannot execute the specified gw_sh: " + spec)
    for candidate in ("gw_sh", str(Path.home() / "Downloads/IDE/bin/gw_sh")):
        found = shutil.which(candidate)
        if found:
            return str(Path(found).absolute())
    raise SystemExit("Gowin CLI not found. Supply --gw-sh /absolute/path/to/IDE/bin/gw_sh")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="only check all package inputs, no Gowin needed")
    parser.add_argument("--gw-sh", help="installed Gowin gw_sh or gw_sh.exe")
    args = parser.parse_args()
    changed = preflight()
    if args.check:
        raise SystemExit(1 if changed else 0)
    shell = find_shell(args.gw_sh)
    print("Building with", shell, flush=True)
    if run("tools/build_fpga.py", "--gw-sh", shell):
        raise SystemExit("Build failed. See verification/timing/fpga/console.log or the error above.")
    report = ROOT / "verification/timing/fpga/impl/pnr/e203_bldc_soc_tr_content.html"
    print("Inspect the new implementation report:", report, flush=True)
    constraints = run("tools/cdc_sdc.py", "--report", str(report))
    timing = run("tools/check_results.py", "--timing-only")
    sample = run("tools/timing2.py", "--report", str(report), "--console", "verification/timing/fpga/console.log")
    if constraints or timing or sample:
        raise SystemExit("Review required: timing failed or report coverage could not be verified.")
    print("Automated checks passed. Confirm actual CDC pin coverage and reset paths in Gowin.")
