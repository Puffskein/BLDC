#!/usr/bin/env python3
"""Portable isolated CDC regression. Requires Python 3 and Icarus Verilog."""
from pathlib import Path
import hashlib
import json
import os
import shutil
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "sim" / "build_cdc"
REPORT = ROOT / "verification" / "cdc"
RTL = [ROOT / "rtl" / n for n in ("bldc_cdc_sync.sv", "bldc_cdc_mailbox.sv", "bldc_cdc.sv")]
TB = ROOT / "sim" / "tb_bldc_cdc.sv"
CASES = [
    ("18m_100m", 27778, 5000, 1700, 12),
    ("coincident_edges", 25000, 5000, 0, 12),
    ("equal_clocks", 5000, 5000, 0, 12),
    ("equal_shifted", 5000, 5000, 2300, 12),
    ("source_faster", 5000, 27778, 1999, 12),
    ("noninteger_ratio", 17333, 7001, 100, 12),
    ("other_deadtime_width", 27778, 5000, 9999, 8),
]


def run(cmd, log, expected_failure=False):
    start = time.monotonic()
    # Relative ASCII source/output paths also work with Windows Icarus in a
    # workspace whose parent directory contains Chinese characters.
    args = [str(x.relative_to(ROOT)) if isinstance(x, Path) and ROOT in x.parents else str(x) for x in cmd]
    env = dict(os.environ)
    if os.name == "nt":
        # Icarus' internal shell fails on some sandbox TEMP paths containing !.
        # Keep its scratch names relative and ASCII, scoped to this subprocess.
        env.update(TEMP="sim/build_cdc", TMP="sim/build_cdc", TMPDIR="sim/build_cdc")
    result = subprocess.run(args, cwd=ROOT, env=env, text=True, input="",
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=90)
    log.write_text(result.stdout, encoding="utf-8")
    if expected_failure:
        ok = result.returncode != 0 and any(s in result.stdout for s in (
            "source must keep frozen config until done", "all config bits coherent"))
    else:
        ok = result.returncode == 0
    if not ok:
        print(result.stdout)
        raise RuntimeError(f"command failed: {cmd}; see {log}")
    return result.stdout, round(time.monotonic() - start, 3)


def main():
    for tool in ("iverilog", "vvp"):
        if not shutil.which(tool):
            raise RuntimeError(f"Missing {tool}; Ubuntu: sudo apt install iverilog")
    BUILD.mkdir(parents=True, exist_ok=True)
    REPORT.mkdir(parents=True, exist_ok=True)
    # Remove prior summary first: an interrupted/failed rerun must not retain PASS.
    summary = REPORT / "summary.json"
    summary.write_text(json.dumps({"status": "RUNNING"}), encoding="utf-8")
    records = []
    compiled = {}
    for name, bh, mh, phase, width in CASES:
        if width not in compiled:
            target = BUILD / f"cdc_dt{width}.vvp"
            run(["iverilog", "-g2012", "-Wall", "-s", "tb_bldc_cdc",
                 f"-Ptb_bldc_cdc.DT_W={width}", "-o", target, *RTL, TB],
                REPORT / f"compile_dt{width}.log")
            compiled[width] = target
        output, seconds = run(["vvp", compiled[width], f"+B_HALF_PS={bh}",
                               f"+M_HALF_PS={mh}", f"+PHASE_PS={phase}"], REPORT / f"{name}.log")
        lines = [s for s in output.splitlines() if s.startswith("PASS:")]
        if len(lines) != 1:
            raise RuntimeError(f"Missing unique PASS in {name}")
        records.append({"case": name, "seconds": seconds, "result": lines[0]})
        print(name + ": " + lines[0], flush=True)
    _, seconds = run(["vvp", compiled[12], "+MUTATE_SOURCE=1"],
                     REPORT / "negative_source_mutation.log", expected_failure=True)
    records.append({"case": "negative_source_mutation", "seconds": seconds,
                    "result": "PASS: illegal source mutation detected (expected simulation failure)"})
    sources = RTL + [TB, Path(__file__).resolve()]
    report = {"status": "PASS", "scope": "isolated CDC RTL; stub register/core owners",
              "not_proven": ["metastability/MTBF", "post-route timing", "full BLDC/SoC", "physical Break"],
              "runs": records,
              "sha256": {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in sources}}
    summary.write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"CDC REGRESSION PASS: {len(records)} runs; {summary}")


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, subprocess.TimeoutExpired) as exc:
        print(f"CDC REGRESSION FAIL: {exc}", file=sys.stderr)
        sys.exit(1)
