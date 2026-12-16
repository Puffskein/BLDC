"""Build an isolated Primer 25K RTL tree and optionally check it with Icarus."""

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import xml.etree.ElementTree as ET

sys.dont_write_bytecode = True
from fix_plic import fix_plic

BOARD = Path("rtl/boards/primer25k")
CORE = Path("rtl/core")
SIM = Path("sim/primer25k")
CHAIN = [
    ("e203_primer25k_top", None),
    ("e203_soc_demo", "u_soc"),
    ("e203_soc_top", "e203_soc_ins"),
    ("e203_subsys_top", "u_e203_subsys_top"),
    ("e203_subsys_main", "u_e203_subsys_main"),
    ("e203_subsys_perips", "u_e203_subsys_perips"),
]
SIGNALS = [
    ("input  [2:0]", "hall_async_i"),
    ("input       ", "break_async_i"),
    ("output [2:0]", "hi_on_o"),
    ("output [2:0]", "lo_on_o"),
    ("input       ", "clk_motor_i"),
    ("input       ", "safe_async_ni"),
]


def read(path):
    return path.read_text(encoding="utf-8")


def write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(text.encode("utf-8"))


def replace(text, old, new):
    if text.count(old) != 1:
        raise ValueError(f"Expected one occurrence of {old!r}. Check the source revision.")
    return text.replace(old, new, 1)


def active(text):
    return re.sub(r"/\*.*?\*/|//[^\n]*", "", text, flags=re.S)


def clock(out, soc):
    # Keep the original 50 MHz lock qualification, system reset and RTC divider.
    path = out / BOARD / "clk_unit.v"
    text = read(path)
    text = replace(text, "    output lock ", "    output clkout_motor,    // 100 MHz motor clock\n    output lock ")
    text = replace(text, ".CLKOUT1()", ".CLKOUT1(clkout_motor)")
    text = replace(text, 'defparam pll.CLKOUT1_EN = "FALSE";',
                   'defparam pll.CLKOUT1_EN = "TRUE";\n'
                   '    defparam pll.ODIV1_SEL = 9; // 900 MHz / 9 = 100 MHz\n'
                   "    defparam pll.CLK1_IN_SEL = 1'b0;\n"
                   "    defparam pll.CLK1_OUT_SEL = 1'b0;")
    write(path, text)
    sdc = Path("gowin_prj/primer25k.sdc")
    write(out / sdc, replace(read(soc / sdc), "# Use the surviving",
          "create_generated_clock -name motor100 -source [get_ports {clk50}] "
          "-multiply_by 2 [get_pins {u_soc/clk_unit/pll/CLKOUT1}]\n# Use the surviving"))

    # Strictly a simulation fixture. Never enter sources.f as a vendor primitive.
    model = SIM / "plla_test_model.v"
    text = replace(read(soc / model), "ODIV0_SEL=50,", "ODIV0_SEL=50, ODIV1_SEL=1, CLK1_IN_SEL=0, CLK1_OUT_SEL=0,")
    text = replace(text, "assign {CLKOUT1,CLKOUT2", """reg motor_oscillator = 0;
    always #5 motor_oscillator = ~motor_oscillator;
    assign CLKOUT1 = motor_oscillator;
    assign {CLKOUT2""")
    text = replace(text, "15'b0", "14'b0")
    text = replace(text, "MDIV_FRAC_SEL != 0",
                   'CLKOUT0_EN != "TRUE" || CLKOUT1_EN != "TRUE" || ODIV1_SEL != 9 ||\n'
                   "            CLK1_IN_SEL != 0 || CLK1_OUT_SEL != 0 || MDIV_FRAC_SEL != 0")
    write(out / model, replace(text, "50 -> 18 MHz", "50 -> 18/100 MHz"))
    test = SIM / "tb_clock.sv"
    text = replace(read(soc / test), "wire sysclk,", "wire motorclk, sysclk,")
    text = replace(text, ".clkout_system(sysclk)", ".clkout_system(sysclk), .clkout_motor(motorclk)")
    text = replace(text, "    task check_qualification;", """    realtime stamp;
    task check_qualification;""")
    text = replace(text, "        end\n    endtask", """            @(posedge motorclk); stamp = $realtime;
            repeat (100) @(posedge motorclk);
            if ($realtime - stamp != 1000.0) $fatal(1, "Motor cycle != 10 ns");
            @(posedge sysclk); stamp = $realtime;
            repeat (18) @(posedge sysclk);
            if ($realtime - stamp < 999.9 || $realtime - stamp > 1000.1)
                $fatal(1, "System clock != 18 MHz");
        end
    endtask""")
    write(out / test, replace(text, "power-up,", "18/100 MHz, power-up,"))


BLDC = """  // O13, 0x1004_0000..0x1004_0fff. Signal names are inherited from
  // the E203 fabric. This slave speaks ICB directly with no AXI conversion.
  wire bldc_ok_n = safe_async_ni & rst_n & bus_rst_n;
  wire bldc_bus_rst_n, bldc_motor_rst_n;
  bldc_cdc_reset_sync u_bldc_bus_reset (
    // A link reset cannot cancel a response owned by the live ICB master.
    .clk_i(clk), .async_rst_ni(rst_n & bus_rst_n), .rst_no(bldc_bus_rst_n)
  );
  bldc_cdc_reset_sync u_bldc_motor_reset (
    .clk_i(clk_motor_i), .async_rst_ni(bldc_ok_n), .rst_no(bldc_motor_rst_n)
  );
  bldc_icb u_bldc (
    .clk_bus_i(clk), .rst_bus_ni(bldc_bus_rst_n),
    .clk_motor_i(clk_motor_i), .rst_motor_ni(bldc_motor_rst_n),
    .icb_cmd_valid_i(expl_axi_icb_cmd_valid),
    .icb_cmd_ready_o(expl_axi_icb_cmd_ready),
    .icb_cmd_addr_i (expl_axi_icb_cmd_addr),
    .icb_cmd_read_i (expl_axi_icb_cmd_read),
    .icb_cmd_wdata_i(expl_axi_icb_cmd_wdata),
    .icb_cmd_wmask_i(expl_axi_icb_cmd_wmask),
    .icb_rsp_valid_o(expl_axi_icb_rsp_valid),
    .icb_rsp_ready_i(expl_axi_icb_rsp_ready),
    .icb_rsp_rdata_o(expl_axi_icb_rsp_rdata),
    .icb_rsp_err_o  (expl_axi_icb_rsp_err),
    .hall_async_i(hall_async_i), .break_async_i(break_async_i),
    .safe_async_ni(bldc_ok_n), .hi_on_o(hi_on_o), .lo_on_o(lo_on_o),
    .irq_o(pwm0_irq_0) // PLIC source ID 40
  );
"""


def peripheral(text):
    base = re.sub(r"\s+", "", active(text))
    for required in [".O13_BASE_ADDR(32'h1004_0000)", ".O13_BASE_REGION_LSB(12)",
                     ".o13_icb_enable(1'b1)", "assignexpl_axi_icb_rsp_err=1'b1;"]:
        if required not in base:
            raise ValueError(f"Unexpected O13 revision, missing {required}")
    start = text.index("  // O13 (0x10040000..0x10040fff) is RESERVED")
    end = text.index("endmodule", start)
    text = text[:start] + BLDC + text[end:]
    text = text.replace("Reserved O13 window; returns an error until a peripheral is integrated",
                        "BLDC O13, active ICB slave")
    # Do not let removed peripherals drive Z into the real PLIC.
    unused = ["qspi0_irq", "qspi1_irq", "qspi2_irq", "uart1_irq", "i2c_mst_irq"]
    unused += [f"pwm{j}_irq_{k}" for j in range(3) for k in range(4) if j or k]
    body = active(text)
    for irq in unused:
        if len(re.findall(rf"\b{irq}\b", body)) != 1:
            raise ValueError(f"Review IRQ driver for {irq} before integration")
    ties = "".join(f"  assign {irq} = 1'b0;\n" for irq in unused)
    return replace(text, "endmodule", "  // IRQ lines of disabled peripherals.\n" + ties + "endmodule")


def wrappers(out):
    for i, (module, _) in enumerate(CHAIN):
        path = out / (BOARD if i == 0 else CORE) / (module + ".v")
        text = read(path)
        ports = SIGNALS if i >= 2 else SIGNALS[:4]
        decl = "".join(f"\n    {kind} {name}," for kind, name in ports)
        text, n = re.subn(rf"(\bmodule\s+{module}\s*\()", r"\g<1>" + decl, text)
        if n != 1:
            raise ValueError(f"Unexpected port header: {module}")
        if i == 0:
            text = "// Primer 25K simulation top. No power-stage pin mapping.\n" + text[text.index("module e203_primer25k_top"):]
            text = replace(text, "    wire [31:0] gpio_in", """    // Logical output interlock independent of all bus writes.
    wire [2:0] hi_req, lo_req;
    localparam BOARD_OUTPUT_ALLOWED = 1'b0;
    assign hi_on_o = BOARD_OUTPUT_ALLOWED ? hi_req : 3'b000;
    assign lo_on_o = BOARD_OUTPUT_ALLOWED ? lo_req : 3'b000;
    wire [31:0] gpio_in""")
        if i == 1:
            text = replace(text, "    wire pll_lock;", "    wire pll_lock;\n    wire clk_motor_i;")
            text = replace(text, ".lock(pll_lock)", ".clkout_motor(clk_motor_i), .lock(pll_lock)")
            text = replace(text, "assign reset_n = reset_count[11];",
                           "assign reset_n = reset_count[11];\n    wire safe_async_ni = clocks_ready & reset_n;")
        if i + 1 < len(CHAIN):
            child, inst = CHAIN[i+1]
            nets = {"hi_on_o": "hi_req", "lo_on_o": "lo_req"} if i == 0 else {}
            args = "".join(f"\n    .{name}({nets.get(name, name)}),"
                          for _, name in (SIGNALS if i else SIGNALS[:4]))
            text, n = re.subn(rf"(\b{child}\s+{inst}\s*\()", r"\g<1>" + args, text)
            if n != 1:
                raise ValueError(f"Unexpected hierarchy: {module} -> {inst}")
        else:
            text = peripheral(text)
        write(path, text)
    path = out / CORE / "sirv_plic_man.v"
    write(path, fix_plic(read(path)))
    if "plic_irq_i_39=pwm0_irq_0;" not in re.sub(r"\s+", "", active(read(out / CORE / "e203_subsys_plic.v"))):
        raise ValueError("Review PLIC ID 40 wiring")


def fabric_test(out, soc):
    # Test bench ties every unused peripheral input to a width-matched zero.
    header = active(read(out / CORE / "e203_subsys_perips.v")).split(");", 1)[0]
    inputs = re.findall(r"\binput\s+(?:\[([^\]]+)\]\s*)?(\w+)", header)
    mapping = dict(clk="clk", rst_n="rst_n", bus_rst_n="rst_n", clk_motor_i="motorclk",
                   safe_async_ni="safety", hall_async_i="hall", break_async_i="brake",
                   ppi_icb_cmd_valid="cmd_valid", ppi_icb_cmd_addr="addr", ppi_icb_cmd_read="cmd_read",
                   ppi_icb_cmd_wdata="wdata", ppi_icb_cmd_wmask="wmask", ppi_icb_rsp_ready="rsp_ready")
    if set(mapping).difference(name for width,name in inputs):
        raise ValueError("Review PPI input ports")
    def bind(width,name):
        if name in mapping:
            return mapping[name]
        if not width:
            return "1'b0"
        if not name.endswith(("_rdata","_wdata","_addr")):
            raise ValueError("Review tie width for " + name)
        return "32'b0"
    write(out / "sim/perips_inputs.svh",
          "".join(f".{p}({bind(w,p)}),\n" for w,p in inputs))
    shutil.copyfile(Path(__file__).resolve().parents[1]/"sim/tb_bldc_o13.sv",out/"sim/tb_bldc_o13.sv")


def prepare(soc, out):
    project = Path(__file__).resolve().parents[1]
    gprj = soc / "gowin_prj/e203_primer25k.gprj"
    tree = ET.parse(gprj)
    if tree.find("Device").get("pn") != "GW5A-LV25MG121NC1/I0":
        raise ValueError("Expected the GW5A Primer 25K project")
    if any(src == out or src in out.parents for src in (soc, project / "rtl")):
        raise ValueError("Keep generated files outside the source trees")
    if out.exists() and (not out.is_dir() or any(out.iterdir())):
        raise ValueError("--out must name a new or empty directory")
    if not (project / "rtl/bldc_icb.sv").is_file():
        raise FileNotFoundError("Missing rtl/bldc_icb.sv")
    sources = [Path("sim/timescale.v")]
    for item in tree.findall("FileList/File"):
        if item.get("type") == "file.verilog" and item.get("enable") == "1":
            src = (gprj.parent / item.get("path")).resolve()
            sources.append(src.relative_to(soc))
    if CORE / "e203_clk_unit.v" in sources or sources.count(BOARD / "clk_unit.v") != 1:
        raise ValueError("Expected exactly one 25K clock unit")
    for rel in sources:
        (out / rel).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(soc / rel, out / rel)
    # Motor sources have a single authoritative location in the repository.
    for path in sorted((project / "rtl").glob("*.sv*")):
        if path.suffix not in (".sv", ".svh"):
            continue
        rel = Path("rtl/bldc") / path.name
        (out / rel).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(path, out / rel)
        if path.suffix == ".sv":
            sources.append(rel)
    clock(out, soc)
    wrappers(out)
    fabric_test(out, soc)
    write(out / "sources.f", "".join(rel.as_posix() + "\n" for rel in sources))
    print(f"Prepared {len(sources)} simulation sources at {out}", flush=True)


def check(out):
    def run(*args, passed=None):
        # Isolate console handles for native Windows Icarus in long paths.
        proc = subprocess.run(args, cwd=out, env=dict(os.environ, TMP=".", TEMP=".", TMPDIR="."),
                              capture_output=True, input=b"", timeout=180)
        log = (proc.stdout + proc.stderr).decode("utf-8", errors="replace").replace("\r\n", "\n")
        print(log, end="", flush=True)
        if proc.returncode or "FATAL:" in log or "ERROR:" in log:
            raise RuntimeError("Icarus failed for " + str(args[:4]))
        if passed and passed not in log:
            raise RuntimeError(f"Simulation did not report {passed!r}")

    iv = ["iverilog", "-g2012", "-I", "rtl/core", "-I", "rtl/bldc", "-I", "sim"]
    model = (SIM / "plla_test_model.v").as_posix()
    run(*iv, "-s", "e203_primer25k_top", "-tnull", "-f", "sources.f", model)
    print("PASS: full Primer 25K top elaboration", flush=True)
    run(*iv, "-s", "tb_clock", "-o", "clock.vvp", model, (BOARD / "clk_unit.v").as_posix(),
        (SIM / "tb_clock.sv").as_posix())
    run("vvp", "clock.vvp", passed="PASS: primer25k clock control")
    run(*iv, "-s", "tb_bldc_o13", "-o", "o13.vvp", "-f", "sources.f", "sim/tb_bldc_o13.sv")
    run("vvp", "o13.vvp", passed="PASS O13+PLIC")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--soc", type=Path, required=True, help="Unmodified soc/e203 directory")
    parser.add_argument("--out", type=Path, required=True, help="New or empty output directory")
    parser.add_argument("--check", action="store_true", help="Elaborate the board and simulate clocks and O13")
    args = parser.parse_args()
    prepare(args.soc.resolve(), args.out.resolve())
    if args.check:
        check(args.out.resolve())
