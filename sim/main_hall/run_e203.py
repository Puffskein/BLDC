"""Boot a 16 KiB ITCM image on the staged Primer 25K design in Icarus."""
import argparse
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
from tempfile import TemporaryDirectory


def run(command, cwd, log):
    # Short relative temp names also work with Windows Icarus in Unicode paths.
    result = subprocess.run(command, cwd=cwd, timeout=600, input=b"", capture_output=True,
                            env=dict(os.environ, TMP=".", TEMP=".", TMPDIR="."))
    data = result.stdout + result.stderr
    log.write_bytes(data)
    text = data.decode("utf-8", errors="replace")
    print(text.replace("\r\n", "\n"), end="", flush=True)
    result.check_returncode()
    return text


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project", required=True, type=Path, help="Original BLDC root")
    parser.add_argument("--soc", required=True, type=Path, help="Output of prepare_soc.py")
    parser.add_argument("--hex", required=True, type=Path, help="ram.hex from build_fw.py")
    parser.add_argument("--out", required=True, type=Path, help="Simulation output directory")
    parser.add_argument("--full-lock", action="store_true", help="Wait for all 100000 lock cycles")
    parser.add_argument("--events", action="store_true", help="Inject one period event, then pulse Break")
    parser.add_argument("--no-vcd", action="store_true", help="Disable the compact signal trace")
    args = parser.parse_args()
    soc, out = args.soc.resolve(), args.out.resolve()
    original = args.project.resolve() / "soc/e203"
    itcm = Path("rtl/core/e203_itcm_ram.v")
    if (original / itcm).read_bytes() != (soc / itcm).read_bytes():
        parser.error("The staged ITCM RTL differs from the original project")
    if original in (out, *out.parents) or soc == out or soc / "rtl" in (out, *out.parents):
        parser.error("Use a separate output directory outside the original SoC")
    image = args.hex.read_bytes()
    words = image.splitlines()
    if len(words) != 2048 or not all(re.fullmatch(rb"[0-9a-fA-F]{16}", w) for w in words):
        parser.error("Expected 2048 lines, each containing a 64-bit ITCM word in hex")
    # Recreate the $readmemh relative path in this run's output only.
    sim = out / "sim"
    sim.mkdir(parents=True, exist_ok=True)
    target = out / "firmware/base/build/ram.hex"
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(image)
    print("ITCM sha256", hashlib.sha256(image).hexdigest(), flush=True)
    top = "tb_e203_events" if args.events else "tb_e203_hall"
    tests = ["tb_e203_hall.sv"]
    if args.events:
        tests.append("tb_e203_events.sv")
    # Keep native tool arguments relative and ASCII even if the original
    # project, staged SoC, testbench and output live on separate drives.
    with TemporaryDirectory(dir=out) as tmp:
        work = Path(tmp)
        shutil.copytree(soc / "rtl", work / "rtl")
        for rel in ("sources.f", "sim/timescale.v", "sim/primer25k/plla_test_model.v"):
            (work / rel).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(soc / rel, work / rel)
        for test in tests:
            shutil.copyfile(Path(__file__).resolve().with_name(test), work / test)
        run(["iverilog", "-g2012", "-I", "rtl/core", "-I", "rtl/bldc",
             "-s", top, "-o", "../sim/cpu.vvp",
             "-f", "sources.f", "sim/primer25k/plla_test_model.v", *tests],
            work, out / "compile.log")
    flags = [] if args.full_lock else ["+fast_lock"]
    if not args.no_vcd:
        flags.append("+vcd")
    text = run(["vvp", "cpu.vvp", *flags], sim, out / "run.log")
    if "PASS: " + top not in text or "ERROR:" in text:
        raise RuntimeError("Missing successful CPU test result")


if __name__ == "__main__":
    main()
