"""Run isolated timing-related RTL tests, without generating VCDs by default."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory

SIM = Path(__file__).resolve().parent
SOC = SIM.parent
OUT = SOC / "verification/timing"
OFFSETS = (0, 1700, 2777, 2778, 2779)


def checked(cmd, work):
    result = subprocess.run(cmd, cwd=work, env=dict(os.environ, TMP=".", TEMP=".", TMPDIR="."),
                            input=b"", capture_output=True, timeout=150)
    log = (result.stdout + result.stderr).decode(errors="replace").replace("\r", "")
    if result.returncode or re.search(r"(?i)fatal:|error:|warning:", log):
        raise RuntimeError(f"{cmd}\n{log}")
    return log


def simulate(with_waves=False):
    sources = [*sorted((SOC / "rtl/bldc").glob("*.sv*")), SIM / "master.svh"]
    cases = {"tb_timing": "PASS timing", "tb_joint": "PASS joint",
             "tb_break_focus": "PASS trip isolation", "tb_rx_frame": "PASS RX frame",
             "tb_cmd_format": "PASS CMD", "tb_hall_pipeline": "PASS Hall pipeline",
             "tb_hall_edge": "PASS Hall edge", "tb_hall_frame": "PASS Hall frame"}
    waves = {"tb_timing": "timing.vcd", "tb_cmd_format": "cmd.vcd",
             "tb_hall_pipeline": "hall_pipeline.vcd", "tb_hall_edge": "hall_edge.vcd",
             "tb_hall_frame": "hall_frame.vcd"}
    reference = SIM / "bldc_hall_timing3.sv"
    original = reference.read_bytes().replace(b"module bldc_hall_timing3 #(", b"module bldc_hall #(", 1)
    if hashlib.sha256(original).hexdigest() != "74f0c8366bbcd1056dce89d0d1edd1e0326855f3518f9f633af863bfa0832b72":
        raise ValueError("The simulation reference no longer matches Timing3")
    sources.append(reference)
    sources.extend(SIM / (top + ".sv") for top in cases)
    summary = {"status": "RUNNING", "sha256": {f.name: hashlib.sha256(f.read_bytes()).hexdigest()
                                               for f in sources}, "passed": 0}
    status = OUT / "directed.json"
    status.write_text(json.dumps(summary, indent=2), encoding="utf8")
    with TemporaryDirectory(prefix="bldc_") as directory, (OUT / "directed.log").open("w",encoding="utf8") as log:
        work = Path(directory)
        for f in sources:
            shutil.copyfile(f, work / f.name)
        for top, marker in cases.items():
            rtl = [f.name for f in sources if f.parent != SIM and f.suffix == ".sv"]
            if top == "tb_hall_pipeline":
                rtl.append(reference.name)
            checked(["iverilog", "-g2012", "-s", top, "-o", "run.vvp", *rtl, top + ".sv"], work)
            offsets = OFFSETS
            if top in ("tb_break_focus", "tb_hall_pipeline"):
                offsets = (0,)
            elif top in ("tb_hall_edge", "tb_hall_frame"):
                # The 20 MHz rising edge aligns with every fifth 100 MHz
                # rising edge at zero offset. Straddle it by one ps.
                offsets += (1, 9999)
            for off in offsets:
                for lead in range(3) if top == "tb_rx_frame" else [None]:
                    args = ["vvp", "-i", "run.vvp", f"+OFFSET_PS={off}"]
                    if lead is not None:
                        args.append(f"+LEAD={lead}")
                    if with_waves and top in waves and not off:
                        args.append("+dump")
                    report = checked(args, work)
                    log.write(report)
                    if report.count(marker) != 1:
                        raise RuntimeError(report)
                    if "+dump" in args:
                        wave = waves[top]
                        shutil.copyfile(work / wave, OUT / wave)
                    print(next(x for x in report.splitlines() if marker in x), flush=True)
                    summary["passed"] += 1
    summary["log_sha256"] = hashlib.sha256((OUT/"directed.log").read_bytes()).hexdigest()
    summary["status"] = "PASS"
    status.write_text(json.dumps(summary, indent=2)+"\n", encoding="utf8")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--waves", action="store_true")
    parser.add_argument('--soc',action='store_true',help='run J SoC tests including UART, then draw all timing views')
    parser.add_argument('--render-only',action='store_true',help='use existing VCD files')
    args = parser.parse_args()
    OUT.mkdir(parents=True,exist_ok=True)
    if not args.render_only:
        simulate(args.waves or args.soc)
        if args.soc:
            subprocess.run([sys.executable,'-B',str(SIM/'run_checks.py'),'--soc'],cwd=SOC,check=True)
    if args.soc or args.render_only:
        from timing_views import draw
        draw(OUT,cpu=args.soc)
