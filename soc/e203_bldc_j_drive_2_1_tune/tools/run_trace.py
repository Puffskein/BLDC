"""Reproduce GUARD fault records with serial ADC stimuli. No hardware access."""
import os
from pathlib import Path
import subprocess

OUT = Path(__file__).resolve().parents[1] / "sim/build/trace"
TRACES = [
    (24, "scenario"),
    (28, "armed frame cal bad trip"),
    (24, "adc_seq u v w peak level trip_seq trip_mask first_u first_v first_w zero_u zero_v zero_w"),
    (24, "bad_seq bad_mask"),
    (28, "post"),
    (24, "best max_u max_v max_w"),
]


def run(args):
    proc = subprocess.run(args, cwd=OUT, env=dict(os.environ, TEMP=".", TMP=".", TMPDIR="."),
                          input=b"", stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=90)
    text = proc.stdout.decode("utf-8", errors="replace").replace("\r\n", "\n")
    print(text, end="")
    proc.check_returncode()
    return text


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    rtl = "../../../rtl/bldc/"
    run(["iverilog", "-g2012", "-Wall", "-I"+rtl, "-s", "tb_trip_trace", "-o", "trace.vvp",
         *(rtl+"bldc_"+f+".sv" for f in ("ads7866", "adc_guard", "regs")),
         "../../../sim/tb_trip_trace.sv"])
    text = run(["vvp", "-N", "trace.vvp"])
    if text.count("PASS ") != 5 or "ERROR:" in text:
        raise SystemExit("Incomplete trace regression")
    signals = {}
    with (OUT / "trip_trace.vcd").open(encoding="ascii") as wave:
        for line in wave:
            if "$enddefinitions" in line:
                break
            if "$var " in line:
                fields = line.split()
                signals[fields[4]] = "".join(fields[4:-1])
    lines = ['[dumpfile] "trip_trace.vcd"']
    for fmt, group in TRACES:
        lines.append(f"@{fmt}")
        lines.extend("tb_trip_trace." + signals[name] for name in group.split())
    (OUT / "trip_trace.gtkw").write_text("\n".join(lines)+"\n", encoding="ascii", newline="\n")
    (OUT / "run.log").write_text(text, encoding="utf8")
    print("Waves and log in sim/build/trace")


if __name__ == "__main__":
    main()
