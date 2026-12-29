#!/usr/bin/env python3
"""Build the BLDC J-DRIVE firmware on Windows or Ubuntu with GNU RISC-V + Newlib."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
FW = ROOT / "firmware/base"
OUT = FW / "build"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", default=os.environ.get("CROSS_COMPILE", "riscv-none-elf-"))
    args = parser.parse_args()
    def tool(name):
        command = args.prefix + name + (".exe" if os.name == "nt" else "")
        return shutil.which(command)

    gcc = tool("gcc")
    if not gcc:
        parser.error("Add a RISC-V bare-metal GCC to PATH or specify --prefix /path/bin/riscv-none-elf-")
    if not tool("objcopy") or not tool("size"):
        parser.error("The same toolchain must provide objcopy and size")
    if os.name == "nt" and not gcc.isascii():
        parser.error("On Windows put the compiler in an ASCII path; GNU ld cannot resolve libraries through this Unicode path")
    OUT.mkdir(parents=True, exist_ok=True)
    # Invalidate the old seal before starting; failed builds cannot pass preflight.
    (OUT / "primer25k_firmware.json").unlink(missing_ok=True)
    log_path = OUT / "build.log"
    with log_path.open("w", encoding="utf-8") as log:
        def run(command):
            log.write("COMMAND: " + repr(command) + "\n")
            log.flush()
            result = subprocess.run(command, cwd=FW, input=b"", stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            output = result.stdout.decode("utf-8", errors="replace")
            log.write(output)
            log.flush()
            if result.returncode:
                print(output)
                raise RuntimeError(f"Command failed ({result.returncode}); see {log_path}")
            return output

        print(run([gcc, "--version"]).splitlines()[0], flush=True)
        specs = run([gcc, "-print-file-name=nano.specs"]).strip()
        if not Path(specs).is_file():
            raise RuntimeError("This project requires a bare-metal Newlib toolchain with nano.specs")
        flags = ["-march=rv32imac_zicsr", "-mabi=ilp32", "-mcmodel=medlow", "-msmall-data-limit=8",
                 "-mdiv", "-Os", "-g3", "-fsigned-char", "-ffunction-sections", "-fdata-sections",
                 "-fno-common", "-DNO_INIT"]
        includes = ["src", "src/bsp/hbird-e200", "src/bsp/hbird-e200/drivers",
                    "src/bsp/hbird-e200/env", "src/bsp/hbird-e200/include",
                    "src/bsp/hbird-e200/include/headers", "src/bsp/hbird-e200/stubs"]
        flags += ["-I" + item for item in includes]
        sources = sorted(p for p in (FW / "src").rglob("*") if p.suffix in (".c", ".S"))
        objects = []
        for source in sources:
            rel = source.relative_to(FW)
            obj = Path("build/obj") / rel.with_suffix(".o")
            (FW / obj).parent.mkdir(parents=True, exist_ok=True)
            command = [gcc, *flags]
            if source.suffix == ".c":
                command += ["-std=gnu11", "-include", "sys/cdefs.h"]
            run([*command, "-c", rel.as_posix(), "-o", obj.as_posix()])
            objects.append(obj.as_posix())
        image = "build/e203_bldc_soc"
        # Link the ILP32 non-compressed runtime too when the cross-toolchain omits its C multilib.
        run([gcc, *flags, "-march=rv32ima_zicsr", "-T", "src/bsp/hbird-e200/env/link_itcm.lds", "-nostartfiles",
             "-Wl,--gc-sections", "-Wl,-Map," + image + ".map", "--specs=nano.specs",
             "-o", image + ".elf", *objects])
        run([tool("objcopy"), "-O", "binary", image + ".elf", image + ".bin"])
        print(run([tool("size"), image + ".elf"]), end="")
        print(run([sys.executable, "../../tools/prepare_primer25k.py", "--prepare"]), end="")
    print("BUILD PASS: firmware/base/build/{e203_bldc_soc.elf,e203_bldc_soc.bin,ram.hex}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError) as exc:
        print(f"BUILD FAILED: {exc}", file=sys.stderr)
        sys.exit(1)
