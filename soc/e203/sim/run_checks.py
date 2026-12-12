#!/usr/bin/env python3
"""Validate cleaned SoC inputs and run RTL tests; --soc also executes firmware."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]


def source_hashes():
    return {p.relative_to(ROOT).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest()
            for folder in ("rtl", "firmware/base/src", "sim", "tools", "gowin_prj")
            for p in sorted((ROOT / folder).rglob("*")) if p.is_file()
            and not any(x in p.relative_to(ROOT).parts for x in ("build", "impl", "__pycache__"))}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--soc", action="store_true")
    args = parser.parse_args()
    report = ROOT / "verification" / ("soc" if args.soc else "rtl")
    report.mkdir(parents=True, exist_ok=True)
    # Native Icarus/Gowin can crash when the working directory contains Chinese.
    # All compilations run in a fresh ASCII temporary mirror, even on Ubuntu.
    stage = Path(tempfile.mkdtemp(prefix="ec_",
                                 dir=os.environ.get("BLDC_BUILD_ROOT"))).resolve()
    if not str(stage).isascii():
        raise RuntimeError("Set TMP/TMPDIR to an ASCII path for the HDL tools")
    for folder in ("rtl", "firmware", "sim", "tools", "gowin_prj"):
        shutil.copytree(ROOT / folder, stage / folder,
                        ignore=shutil.ignore_patterns("__pycache__", "impl", "*.vvp"))
    build = stage / "sim/build"
    build.mkdir(parents=True, exist_ok=True)
    # Keep child tools' temporary files out of deeply nested Windows app sandboxes.
    child_env = os.environ.copy()
    child_env.update(TMP=".", TEMP=".", TMPDIR=".")
    summary = {"status": "RUNNING", "scope": "CPU base RTL" + (" + real firmware boot" if args.soc else " only"),
               "stage": str(stage), "sha256": source_hashes(), "tests": []}
    summary_file = report / "summary.json"
    summary_file.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")

    def run(name, command, cwd=stage, marker=None):
        start = time.monotonic()
        result = subprocess.run([str(a) for a in command], cwd=cwd, env=child_env,
                                input=b"", capture_output=True, timeout=600)
        output = (result.stdout + result.stderr).decode("utf-8", errors="replace")
        (report / (name + ".log")).write_text(output, encoding="utf-8")
        ok = result.returncode == 0 and (not marker or marker in output)
        summary["tests"].append({"name": name, "exit_code": result.returncode,
                                 "seconds": round(time.monotonic() - start, 3), "pass": ok})
        if not ok:
            print(output)
            raise RuntimeError(f"{name} failed; see {report}")
        print(f"PASS: {name}", flush=True)

    try:
        tree = ET.parse(stage / "gowin_prj/e203_primer25k.gprj").getroot()
        sources = [(stage / "gowin_prj" / item.get("path")).resolve().relative_to(stage).as_posix()
                   for item in tree.find("FileList") if item.get("type") == "file.verilog"]
        (build / "sources.f").write_text("sim/timescale.v\n" + "\n".join(sources) + "\n", encoding="utf-8")
        assert tree.find("Device").get("pn") == "GW5A-LV25MG121NC1/I0"
        assert all((stage / source).is_file() for source in sources)
        assert "rtl/core/led4_icb.sv" not in sources
        assert "rtl/core/e203_clk_unit.v" not in sources
        cst = (stage / "gowin_prj/primer25k.cst").read_text(encoding="utf-8")
        ports = dict(re.findall(r'IO_LOC\s+"([^"]+)"\s+(\w+);', cst))
        expected = {"clk50": "E2", "reset_btn": "H11", "uart_rx": "B3", "uart_tx": "C3"}
        assert ports == expected
        assert set(re.findall(r'IO_PORT\s+"([^"]+)"', cst)) == set(expected)
        run("clock_compile", ["iverilog", "-g2012", "-s", "tb_clock", "-o", "sim/build/clock.vvp",
                              "sim/primer25k/plla_test_model.v", "rtl/boards/primer25k/clk_unit.v",
                              "sim/primer25k/tb_clock.sv"])
        run("clock", ["vvp", "sim/build/clock.vvp"], marker="PASS: primer25k clock control")
        run("board_elaboration", ["iverilog", "-g2005", "-s", "e203_primer25k_top", "-o",
                                  "sim/build/board.vvp", "-I", "rtl/core",
                                  "-f", "sim/build/sources.f", "sim/primer25k/plla_test_model.v"])
        for top, files in [
            ("tb_wakeup", ["e203_exu_excp.v", "sirv_gnrl_dffs.v"]),
            ("tb_clint", ["e203_subsys_clint.v", "sirv_clint_top.v", "sirv_clint.v",
                          "sirv_gnrl_dffs.v", "sirv_gnrl_bufs.v"]),
        ]:
            target = "sim/build/" + top + ".vvp"
            run(top + "_compile", ["iverilog", "-g2012", "-I", "rtl/core", "-s", top,
                                    "-o", target, "sim/wfi/" + top + ".sv",
                                    *["rtl/core/" + p for p in files]])
            run(top, ["vvp", target], marker="PASS")
        header = (stage / "rtl/core/e203_subsys_perips.v").read_text(encoding="utf-8")
        header = re.sub(r"/\*.*?\*/", "", header, flags=re.S)
        header = re.sub(r"//[^\n]*", "", header)
        header = header.split(");", 1)[0]
        inputs = re.findall(r"\binput\s+(?:\[[^\]]+\]\s*)?(\w+)", header)
        mapping = dict(clk="clk", rst_n="rst_n", bus_rst_n="rst_n", ppi_icb_cmd_valid="cmd_valid",
                       ppi_icb_cmd_addr="addr", ppi_icb_cmd_read="cmd_read", ppi_icb_cmd_wdata="wdata",
                       ppi_icb_cmd_wmask="wmask", ppi_icb_rsp_ready="rsp_ready")
        assert set(mapping).issubset(inputs), "Could not parse the real peripheral input ports"
        connections = [f".{port}({mapping.get(port, chr(39)+'0')})," for port in inputs]
        (build / "perips_inputs.svh").write_text("\n".join(connections) + "\n", encoding="ascii")
        run("reserved_compile", ["iverilog", "-g2012", "-I", "rtl/core", "-I", "sim/build",
                                 "-s", "tb_reserved", "-o", "sim/build/reserved.vvp",
                                 "-f", "sim/build/sources.f", "sim/tb_reserved.sv"])
        run("reserved", ["vvp", "sim/build/reserved.vvp"], marker="PASS: reserved window")
        run("soc_compile", ["iverilog", "-g2012", "-I", "rtl/core", "-s", "tb_base_boot",
                            "-o", "sim/build/soc.vvp", "-f", "sim/build/sources.f",
                            "sim/primer25k/plla_test_model.v", "sim/tb_base_boot.sv"])
        if args.soc:
            run("firmware_preflight", [sys.executable, "tools/prepare_primer25k.py", "--check"],
                marker="FIRMWARE CHECK PASS")
            run("soc_boot", ["vvp", "build/soc.vvp"], cwd=stage / "sim", marker="PASS: CPU base boot")
        summary["status"] = "PASS"
    except Exception as exc:
        summary.update(status="FAIL", error=str(exc))
        raise
    finally:
        summary_file.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
        print(f"Reports: {report}")


if __name__ == "__main__":
    main()
