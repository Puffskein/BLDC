"""Offline timing and metadata tests for the ADC history observer."""
from pathlib import Path
import os
import subprocess


def main():
    root = Path(__file__).resolve().parents[1]
    out = root / "sim/build/capture"
    out.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ, TEMP=".", TMP=".", TMPDIR=".")
    rtl = [f"../../../rtl/bldc/bldc_{s}.sv" for s in ("cdc_sync", "adc_sync", "ads7866")]
    subprocess.run(["iverilog", "-g2012", "-Wall", "-s", "tb_capture",
                    "-o", "capture.vvp", *rtl, "../../../sim/tb_capture.sv"],
                   cwd=out, env=env, check=True, timeout=30, input=b"", stdout=subprocess.PIPE)
    with (out / "run.log").open("w", encoding="utf8", newline="\n") as log:
        for phase in (0, 1, 5, 9, 10, 17, 29, 37, 49):
            cmd = ["vvp", "-N", "capture.vvp", f"+phase={phase}"]
            if phase == 0:
                cmd.append("+wave")
            p = subprocess.run(cmd, cwd=out, env=env, text=True, timeout=30,
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            log.write(p.stdout)
            print(p.stdout, end="", flush=True)
            p.check_returncode()
            if f"PASS capture phase={phase} " not in p.stdout or "ERROR:" in p.stdout:
                raise RuntimeError(f"capture test failed at phase {phase}")
    waves = ["run", "period", "cs", "sck", "observed_sck", "observer.copy_q",
             "observer.token_q", "hall[20:0]", "hi[2:0]", "lo[2:0]", "permit",
             "frame", "capture_valid", "slot[2:0]", "ticks[13:0]", "captured_permission",
             "captured_hi[2:0]", "captured_lo[2:0]", "captured_hall[2:0]", "captured_seq[15:0]",
             "capture[47:0]", "drop", "late", "fault"]
    with (out / "capture.gtkw").open("w", encoding="ascii", newline="\n") as g:
        g.write('[dumpfile] "capture.vcd"\n')
        for signal in waves:
            mode = "@28"
            if signal.startswith(("slot[", "ticks[", "captured_seq[")):
                mode = "@24"
            elif signal.startswith(("hall[", "capture[")):
                mode = "@22"
            g.write(mode + "\ntb_capture." + signal + "\n")


if __name__ == "__main__":
    main()
