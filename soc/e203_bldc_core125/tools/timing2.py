"""Summarize Gowin path samples and compare two independent implementation runs."""
import argparse
import html
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
KINDS = ("Setup", "Hold", "Recovery", "Removal")


def category(src, dst):
    if re.search(r"/u_motor_reset/release_(meta_)?q_s\d+/CLEAR$", dst):
        return "RESET capture"
    if re.search(r"/u_pwm/break_capture_q_[01]_s\d+/PRESET$", dst):
        return "BREAK capture"
    if re.search(r"/u_sirv_gpio/T_3256_(8|9|1[0-3])_s\d+/D$", dst):
        return "GPIO observation"
    if re.search(r"/u_hall/hall_meta_q_[012]_s\d+/D$", dst):
        return "Hall input"
    if "/u_e203_ifu/" in src and "/u_e203_itcm_ram/" in dst and dst.endswith("/CEA"):
        return "IFU to ITCM enable"
    if "/u_hall/hall_sync_q_" in src and "/u_pwm/" in dst:
        return "Hall synced to PWM"
    if "/u_hall/" in src and "/u_pwm/" in dst:
        if "candidate_valid_q" in src or "candidate_changed_q" in src:
            return "Hall precomputed bits to PWM"
        return "Hall other to PWM"
    if "/u_hall/" in src and "/u_hall/" in dst:
        return "Hall internal"
    if "/u_motor_reset/release_q_" in src and "/u_pwm/" in dst and "/drive_q_" in dst and dst.endswith("/D"):
        return "Reset release to deadtime D"
    if "/u_cdc/u_cmd/" in src and "data_q" in src:
        if "/u_irq/" in dst:
            return "CMD to IRQ"
        if "/u_pwm/" in dst:
            return "CMD to PWM"
        if "/cfg_result_o" in dst:
            return "CMD to CFG result"
        return "CMD to other"
    return "other"


def review(report, console=None):
    raw = report.read_text(encoding="utf8", errors="replace")
    plain = html.unescape(re.sub(r"<[^>]*>", " ", raw))
    # Keep the command paired with its own path table, including when
    # the export omits a check or duplicates a table for another corner.
    blocks = re.split(r"report_timing\s+-(setup|hold|recovery|removal)\b", plain, flags=re.I)
    result = {}
    for kind, block in zip(blocks[1::2], blocks[2::2]):
        header = re.search(r"Path\s+Number\s+Path\s+Slack\s+From\s+Node.*?Data\s+Delay", block, re.I | re.S)
        if not header:
            continue
        kind = kind.title()
        if kind in result:
            raise ValueError("Multiple tables for " + kind + ": review each corner separately")
        table = dict(rows=0, negative=0, violations={})
        # The first six columns are enough to identify the path. Stop
        # at the next section. A truncated table is never a sign-off.
        data = block[header.end():].split()
        for i in range(0, len(data)-8, 9):
            num, value, src, dst, launch, capture = data[i:i+6]
            if not num.isdigit() or int(num) != table["rows"]+1:
                break
            slack = float(value)
            table["rows"] += 1
            if slack >= 0:
                continue
            table["negative"] += 1
            group = table["violations"].setdefault(category(src,dst), dict(count=0))
            group["count"] += 1
            if slack < group.get("worst_ns", float("inf")):
                group.update(worst_ns=slack, source=src, destination=dst, launch=launch, capture=capture)
        if table["rows"]:
            result[kind] = table
    if not result:
        raise ValueError("No readable Gowin path tables in " + str(report))
    missing = [k for k in KINDS if k not in result]
    warnings = None
    if console and console.is_file():
        warnings = [s.strip() for s in console.read_text(encoding="utf8", errors="replace").splitlines()
                    if "TA1117" in s]
    return dict(scope="Sampled paths only. Check all endpoints, clocks and exceptions in Gowin.",
                tables=result, missing=missing, TA1117=warnings)


def show(info):
    for name, table in info["tables"].items():
        print(name, "negative/sample", str(table["negative"]) + "/" + str(table["rows"]))
        for label, group in table["violations"].items():
            print("  ",label,group["count"],"worst ns",group["worst_ns"])
    if info["missing"]:
        print("Missing tables:", ", ".join(info["missing"]))
    if info["TA1117"] is None:
        print("TA1117 not checked (no console log).")
    elif info["TA1117"]:
        print("TA1117 requires clock review:", *info["TA1117"], sep="\n")


def run_pair(shell):
    parent = ROOT / "verification"
    parent.mkdir(exist_ok=True)
    dest = Path(tempfile.mkdtemp(prefix="pnr_pair_", dir=parent))
    print("Fresh comparison:", dest, flush=True)
    results = {}
    for tag, defaults in (("fixed_1_1", "0"), ("tool_defaults", "1")):
        folder = dest / tag
        folder.mkdir()
        for name in ("rtl", "tools", "gowin_prj", "firmware"):
            shutil.copytree(ROOT/name, folder/name,
                            ignore=shutil.ignore_patterns("impl", "__pycache__", "*.user", "b6_*"))
        env = dict(os.environ, BLDC_PNR_DEFAULTS=defaults)
        def invoke(tool, *args):
            print(tag, tool, *args, flush=True)
            return subprocess.run([sys.executable,"-B","tools/"+tool,*args],cwd=folder,env=env).returncode

        rec = results[tag] = {"BLDC_PNR_DEFAULTS": defaults, "review_required": True}
        out = folder / "verification/timing/fpga"
        report = out / "impl/pnr/e203_bldc_soc_tr_content.html"
        try:
            rec["build_exit"] = invoke("build_fpga.py", "--gw-sh", shell)
            if rec["build_exit"] == 0:
                rec["sdc_exit"] = invoke("cdc_sdc.py", "--report", str(report))
                rec["timing_exit"] = invoke("check_results.py", "--timing-only")
                if (out/"timing_review.json").exists():
                    rec["timing"] = json.loads((out/"timing_review.json").read_bytes())
                rec["sample"] = review(report, out/"console.log")
                show(rec["sample"])
                sample = rec["sample"]
                if (not rec["sdc_exit"] and not rec["timing_exit"] and
                        not sample["missing"] and sample["TA1117"] == [] and
                        not any(t["negative"] for t in sample["tables"].values())):
                    rec["review_required"] = False
        except (OSError, ValueError) as exc:
            rec["error"] = str(exc)
        target = dest / "comparison.json"
        target.write_text(json.dumps(results, indent=2)+"\n", encoding="utf8")
    print("Saved", target)
    for name, rec in results.items():
        timing = rec.get("timing", {})
        print(name, "Fmax (MHz)", timing.get("fmax_mhz"), "violated endpoints", timing.get("violated_endpoints"))
    print("Inspect the actual options, unconstrained paths, asynchronous release and all CDC pin sets.")
    if any(r["review_required"] for r in results.values()):
        return 2
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--report", type=Path, help="Gowin *_tr_content.html or a pasted timing table")
    mode.add_argument("--compare", action="store_true", help="build both implementations in separate new directories")
    parser.add_argument("--console",type=Path,help="corresponding Gowin console.log")
    parser.add_argument("--gw-sh",help="path to installed gw_sh")
    args = parser.parse_args()
    if args.report:
        info = review(args.report, args.console)
        show(info)
        if (info["missing"] or info["TA1117"] != [] or
                any(t["negative"] for t in info["tables"].values())):
            return 2
        return 0
    shell = shutil.which(args.gw_sh or "gw_sh")
    if not shell and not args.gw_sh:
        shell = shutil.which(str(Path.home()/"Downloads/IDE/bin/gw_sh"))
    if not shell:
        parser.error("Supply --gw-sh /absolute/path/to/IDE/bin/gw_sh")
    for script, options in (("prepare_primer25k.py",["--check"]),("cdc_sdc.py",[])):
        subprocess.run([sys.executable,"-B",str(ROOT/"tools"/script),*options],check=True)
    return run_pair(str(Path(shell).absolute()))


if __name__ == "__main__":
    sys.exit(main())
