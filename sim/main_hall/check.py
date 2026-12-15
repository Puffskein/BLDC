"""Regenerate a separate simulation tree, run RTL tests and boot the real E203."""
import argparse
from difflib import unified_diff
from hashlib import sha256
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import mkdtemp

HERE = Path(__file__).resolve().parent


def digest(path):
    return sha256(path.read_bytes()).hexdigest()


def verify():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--project", type=Path, default=HERE.parents[1], help="Original BLDC root")
    p.add_argument("--out", type=Path, help="New directory for all generated files")
    p.add_argument("--zig", help="Zig 0.13 executable to rebuild firmware instead of using checked ITCM")
    args = p.parse_args()
    src = args.project.resolve()
    fw = src / "firmware/main_hall"
    adapters = src / "tools/main_hall"
    if args.out:
        out = args.out.resolve()
        out.mkdir(parents=True, exist_ok=False)
    else:
        out = Path(mkdtemp(prefix="build_check_",dir=HERE)).resolve()
    print(f"Run folder: {out}", flush=True)
    soc = out / "soc"
    review = out / "regression"
    review.mkdir()
    logs = []
    py = [sys.executable, "-B", "-X", "utf8"]

    def run(command, cwd, name, passed="", old_plic=False):
        r = subprocess.run(command, cwd=cwd, input=b"", capture_output=True, timeout=600,
                           env=dict(os.environ, TMP=".", TEMP=".", TMPDIR=".", PYTHONUTF8="1"))
        text = (r.stdout+r.stderr).decode("utf-8","replace").replace("\r\n","\n")
        # Published logs should not depend on the machine-specific run folder.
        text = text.replace(str(out), "<run>").replace(str(src), "<repo>")
        if text:
            (review/(name+".log")).write_text(text,encoding="utf-8")
        if old_plic:
            if not (r.returncode and "current ID=40 clear40=0" in text and
                    "Read 0c001004 got 00000100 expected 00000000" in text):
                raise RuntimeError("Original PLIC behavior changed. Review fix_plic.py.\n"+text)
            lines = ["EXPECTED: base PLIC returns 40 but leaves pending[40] set"]
        else:
            if r.returncode or passed not in text or "ERROR:" in text or "FATAL:" in text:
                raise RuntimeError(f"{name} exit={r.returncode} missing={passed!r}\n{text}")
            lines = [s for s in text.splitlines() if s.startswith(("ISR ", "PASS", "SIM:"))]
        for line in lines:
            print(line,flush=True)
            logs.append(line)
    run([*py, adapters/"prepare_soc.py","--project",src,"--out",soc,"--check"],
        out,"soc","PASS: PPI O13")

    # Test against exactly the source set used by the staged SoC.
    for file in HERE.glob("tb_*.sv"):
        shutil.copyfile(file, soc/"sim"/file.name)
    shutil.copyfile(src/"soc/e203/rtl/core/sirv_plic_man.v",soc/"sim/original_plic_man.v")
    def unit(top, files, name, opts=(), plus=(), old=False):
        run(["iverilog","-g2012","-DDISABLE_SV_ASSERTION","-s",top,"-o",name+".vvp",*opts,
             "sim/"+top+".sv",*files],soc,name+"_compile")
        run(["vvp",name+".vvp",*plus],soc,name,"PASS",old)
    unit("tb_hall_speed",["rtl/bldc/bldc_hall.sv","rtl/bldc/bldc_speed.sv"],"hall")
    rtl = [s for s in (soc/"sources.f").read_text().splitlines()
           if s.startswith("rtl/bldc/")]
    unit("tb_main_hall",rtl,"locked",["-Ptb_main_hall.RUN=0"])
    unit("tb_main_hall",rtl,"peripheral",plus=["+dump"])
    shutil.copyfile(soc/"main_hall.vcd",review/"main_hall.vcd")
    for old in (True,False):
        files = ["rtl/core/sirv_plic_top.v",
                 "sim/original_plic_man.v" if old else "rtl/core/sirv_plic_man.v",
                 "rtl/core/sirv_LevelGateway.v","rtl/core/sirv_gnrl_dffs.v","rtl/core/sirv_gnrl_bufs.v"]
        unit("tb_plic40",files,"plic_original" if old else "plic_fixed",old=old)

    # Publish readable diffs for review. No second tree of synthesizable SoC sources.
    for file in sorted([*(soc/"rtl").rglob("*.v"), *(soc/"gowin_prj").glob("*.sdc")]):
        rel = file.relative_to(soc)
        orig = src/"soc/e203"/rel
        if not orig.is_file():
            continue
        before = orig.read_text(encoding="utf-8").splitlines(keepends=True)
        after = file.read_text(encoding="utf-8").splitlines(keepends=True)
        if before == after:
            continue
        target = review/"soc_changes"/(rel.as_posix()+".diff")
        target.parent.mkdir(parents=True, exist_ok=True)
        hint = "soc/e203/"+rel.as_posix()
        diff = unified_diff(before,after,fromfile="a/"+hint,tofile="b/"+hint)
        target.write_bytes("".join(row if row.endswith("\n") else row+"\n" for row in diff).encode("utf-8"))

    fw_src = {f.name:digest(f) for f in sorted(fw.iterdir())
              if f.is_file() and f.suffix in (".py",".c",".h",".S",".ld")}
    rom = review/"ram.hex"
    if args.zig:
        zig = Path(args.zig).resolve() if Path(args.zig).exists() else args.zig
        run([*py,fw/"build_fw.py","--zig",zig,"--out",out/"fw"],
            out,"firmware","PASS firmware")
        shutil.copyfile(out/"fw/ram.hex",rom)
    else:
        seal=json.loads((fw/"rom/main/seal.json").read_text(encoding="utf-8"))
        saved=fw/"rom/main/ram.hex"
        if fw_src!=seal["source"] or digest(saved)!=seal["image"]:
            raise RuntimeError("Firmware changed. Supply --zig <Zig 0.13> to rebuild.")
        shutil.copyfile(saved,rom)
        logs.append("PASS: saved firmware source and ram.hex SHA-256 check (no rebuild)")
    (review/"firmware.json").write_text(json.dumps(dict(source=fw_src,image=digest(rom)),
                                                  indent=2)+"\n",encoding="utf-8")
    for name in ("hall","events"):
        folder = out / ("cpu_"+name)
        flags = ["--events"] if name=="events" else []
        run([*py,HERE/"run_e203.py","--project",src,"--soc",soc,"--out",folder,"--hex",rom,
             "--full-lock",*flags],out,"cpu_"+name,"PASS: tb_e203_"+name)
        wave = "tb_e203_"+name+".vcd"
        shutil.copyfile(folder/"sim"/wave,review/wave)
    (review/"summary.txt").write_text("\n".join(logs)+"\n",encoding="utf-8")
    # Reproduction manifest includes staged external dependencies, fixtures and adapter.
    inputs={f.relative_to(src).as_posix():digest(f)
            for d in (src/"sim/main_hall", src/"rtl", adapters, fw) for f in sorted(d.iterdir())
            if f.is_file() and f.suffix in (".py", ".sv", ".svh", ".S", ".c", ".h", ".ld")}
    for item in (soc/"sources.f").read_text().splitlines():
        inputs["generated/"+item]=digest(soc/item)
    (review/"sources.json").write_text(json.dumps(inputs,indent=2)+"\n",encoding="utf-8")
    print("ALL CHECKS PASS",flush=True)


if __name__=="__main__":
    verify()
