"""Offline O13 controller test. Uses Icarus and no physical ports."""
import os
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "sim/build/guard_live"
TRACES = [
    (24, "scenario"),
    (28, "link synced calibrated armed eligible driving permit locked"),
    (28, "cs sck din hold frame frame_err"),
    (24, "raw_u raw_v raw_w peak level"),
    (28, "consume cmd_valid cmd_op running period"),
    (24, "ccr"),
    (28, "hi lo injected trip pause_b motor_trip brk break_in pwm_trip fault irq stop_req"),
]


def preset():
    signals = {}
    with (OUT / "guard_live.vcd").open(encoding="ascii") as stream:
        for row in stream:
            row = row.strip()
            if row.startswith("$var "):
                _, _, _, _, name, *rest = row.split()
                signals[name] = name + "".join(rest[:-1])
            if row.startswith("$enddefinitions"):
                break
    lines = ['[dumpfile] "guard_live.vcd"']
    for fmt, group in TRACES:
        lines.append(f"@{fmt}")
        lines.extend("tb_guard_live." + signals[name] for name in group.split())
    (OUT / "guard_live.gtkw").write_text("\n".join(lines) + "\n", encoding="ascii", newline="\n")


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ, TMP=".", TEMP=".", TMPDIR=".")
    rtl = "../../../rtl/bldc/"
    sources = sorted(rtl + p.name for p in (ROOT / "rtl/bldc").glob("*.sv"))
    subprocess.run(["iverilog", "-g2012", "-Wall", "-I" + rtl, "-s", "tb_guard_live",
                    "-o", "guard_live.vvp", *sources, "../../../sim/tb_guard_live.sv"],
                   cwd=OUT, input=b"", stdout=subprocess.PIPE, env=env, check=True)
    p = subprocess.run(["vvp", "-N", "guard_live.vvp"], cwd=OUT, env=env,
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=450)
    print(p.stdout, end="")
    if p.returncode or "PASS guard_live:" not in p.stdout or "ERROR:" in p.stdout:
        raise SystemExit("Live guard ICB regression failed")
    preset()
    (OUT / "run.log").write_text(p.stdout, encoding="utf8")
    print("Waves and log in sim/build/guard_live")


if __name__ == "__main__":
    main()
