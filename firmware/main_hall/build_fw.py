"""Build the RV32IMA/Zicsr E203 image with the Clang and LLD in Zig 0.13."""
import argparse
import os
from pathlib import Path
import shutil
import struct
import subprocess
from tempfile import TemporaryDirectory


HERE = Path(__file__).resolve().parent
ITCM, DTCM, SIZE = 0x80000000, 0x90000000, 16 * 1024


def itcm_hex(elf: bytes) -> str:
    """Load by physical address, including the DTCM initializers stored in ITCM."""
    if len(elf) < 52 or elf[:6] != b"\x7fELF\x01\x01":
        raise ValueError("Expected a little-endian ELF32 file")
    kind, machine, _, entry, phoff, _, flags, _, stride, count = struct.unpack_from(
        "<HHIIIIIHHH", elf, 16
    )
    if (kind, machine, entry, flags) != (2, 243, ITCM, 0):
        raise ValueError("Expected RISC-V ILP32 at 0x80000000 without RVC")
    if stride != 32 or phoff + count * stride > len(elf):
        raise ValueError("Invalid ELF program headers")
    image = bytearray(SIZE)
    used = bytearray(SIZE)
    reset_code = False
    for i in range(count):
        typ, pos, vma, lma, size, mem, prot, _ = struct.unpack_from(
            "<8I", elf, phoff + stride * i
        )
        if typ != 1:  # PT_LOAD
            continue
        if not any(base <= vma <= vma + mem <= base + SIZE for base in (ITCM, DTCM)):
            raise ValueError(f"Segment outside ITCM/DTCM at {vma:#x}")
        if not size:  # BSS, cleared by boot.S
            continue
        start, end = lma - ITCM, lma - ITCM + size
        if not (0 <= start < end <= SIZE and size <= mem and pos + size <= len(elf)):
            raise ValueError(f"Invalid ITCM image segment at {lma:#x}")
        if any(used[start:end]):
            raise ValueError(f"Overlapping ITCM segments at {lma:#x}")
        image[start:end] = elf[pos:pos + size]
        used[start:end] = b"\1" * size
        if prot & 1:  # PF_X, code only
            reset_code |= vma == lma == ITCM
            if (start | size) & 3 or any((image[k] & 3) != 3 for k in range(start, end, 4)):
                raise ValueError("Executable segment contains non-32-bit instructions")
    if not reset_code:
        raise ValueError("Missing reset code at ITCM base")
    return "".join(image[i:i + 8][::-1].hex() + "\n" for i in range(0, SIZE, 8))


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--zig", default="zig", help="Zig 0.13 executable path or command")
    parser.add_argument("--out", required=True, type=Path, help="Firmware output directory")
    args = parser.parse_args()
    path = Path(args.zig).expanduser()
    zig = path.resolve() if path.is_file() else Path(shutil.which(args.zig) or path).resolve()
    if not zig.is_file():
        parser.error(f"Zig executable not found: {args.zig}")
    includes = zig.parent / "lib" / "include"
    if not (includes / "stdint.h").is_file():
        parser.error(f"Missing Zig bundled headers in {includes}")
    out = args.out.expanduser().resolve()
    out.mkdir(exist_ok=True, parents=True)
    # Invoke Zig's Clang driver directly. Zig 0.13's cc wrapper interprets
    # -march as a CPU name and can accidentally keep its default C extension.
    cc = [zig, "clang", "-target", "riscv32-freestanding", "-march=rv32ima_zicsr",
          "-mabi=ilp32", "-mcmodel=medany", "-mno-relax", "-msmall-data-limit=0",
          "-ffreestanding", "-fno-builtin", "-fno-pic", "-fno-stack-protector",
          "-ffunction-sections", "-fdata-sections", "-nostdinc", "-isystem", includes,
          "-Os", "-Wall", "-Wextra", "-c"]
    with TemporaryDirectory(dir=out) as tmp:
        work = Path(tmp)
        env = dict(os.environ, TEMP=tmp, TMP=tmp, TMPDIR=tmp)
        objects = []
        for name in ("boot.S", "bldc_drv.c", "main.c"):
            src = HERE / name
            obj = src.with_suffix(".o").name
            subprocess.run([*cc, src, "-o", obj], cwd=work, env=env, check=True)
            objects.append(obj)
        subprocess.run([zig, "ld.lld", "-m", "elf32lriscv", "--gc-sections",
                        "--no-relax", "-T", HERE / "itcm.ld", "-Map=bldc.map",
                        "-o", "bldc.elf", *objects], cwd=work, env=env, check=True)
        data = itcm_hex((work / "bldc.elf").read_bytes())
        (work / "ram.hex").write_bytes(data.encode("ascii"))
        for name in ("bldc.elf", "bldc.map", "ram.hex"):
            (work / name).replace(out / name)
    print(f"PASS firmware: RV32IMA/Zicsr, 2048 x 64-bit ITCM words in {out}")


if __name__ == "__main__":
    main()
