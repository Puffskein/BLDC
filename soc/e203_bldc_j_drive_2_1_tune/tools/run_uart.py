"""Fast pin-level UART tests. Requires Verilator 5 and C++20. No serial port."""
from pathlib import Path
import argparse, os, subprocess, shutil, tempfile
from soc_wave import shadow_word, write_trace, write_drive_trace
from check_board import ROOT, check, rtl_sources

VR = Path(os.environ["VERILATOR_ROOT"]).resolve()
OUT = ROOT/"sim/build/uart"

def execute(cmd,log,cwd=None):
    env=dict(os.environ,VERILATOR_ROOT=VR.as_posix())
    with (OUT/log).open('w',encoding='utf-8') as f:
        p=subprocess.run(cmd,stdout=f,stderr=subprocess.STDOUT,cwd=cwd or WORK,env=env)
    if p.returncode:
        print((OUT/log).read_text(errors='replace')[-3200:])
        raise SystemExit(f"{log}: failed, code {p.returncode}")


def generate():
    OBJ.mkdir(parents=True, exist_ok=True)
    SIM.mkdir(exist_ok=True)
    original=(ROOT / "sim/primer25k/plla_test_model.v").read_text()
    for src, dst in [('always #25 oscillator = ~oscillator;', ''),
        ('assign CLKOUT0 = oscillator;', 'assign CLKOUT0 = hall_loop.sys20;'),
        ('always #5 motor_oscillator = ~motor_oscillator;', ''),
        ('assign CLKOUT1 = motor_oscillator;', 'assign CLKOUT1 = hall_loop.motor100;')]:
        assert original.count(src)==1,src
        original=original.replace(src,dst)
    (WORK/"ideal_pll.v").write_text(original)
    files = rtl_sources() + ["sim/hall_loop.sv"]
    for name in files+["rtl/bldc/bldc_defs.svh","sim/uart_test.cpp"]:
        (WORK/name).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(ROOT/name,WORK/name)
    if args.bad_vector:
        # Deliberate negative control in the simulation scratch copy only.
        # Break the V phase HOLD stimulus. Keep the expected checks, firmware
        # and board project byte-for-byte unchanged.
        scratch = WORK/"rtl/bldc/bldc_regs.sv"
        original = scratch.read_text(encoding="utf8")
        key = "step_q == 1 ? 12'd1888 : 12'd2048"
        if original.count(key) != 1:
            raise SystemExit("Missing unique HOLD input for negative control")
        scratch.write_text(original.replace(key, key.replace("1888","2048")),encoding="utf8")
    (WORK/"sources.f").write_text("\n".join(files)+"\nideal_pll.v\n", encoding="ascii")
    exe=VR/"bin"/("verilator_bin.exe" if os.name=="nt" else "verilator_bin")
    execute([str(exe) if exe.is_file() else "verilator","--cc","--top-module","hall_loop","--prefix","Vloop",
        "-DSHADOW_WORD="+str(shadow_word(ROOT/"firmware/base/build/e203_bldc_soc.elf")),
        "-I"+(WORK/"rtl/core").as_posix(),"-I"+(WORK/"rtl/bldc").as_posix(),
        "--no-timing","--timescale","1ns/1ps","-Wno-fatal","-Wno-TIMESCALEMOD",
        "-Wno-WIDTHEXPAND","-Wno-WIDTHTRUNC","--Mdir","obj","-f","sources.f"],"gen.log")
    print("Generated RTL model",flush=True)


def compile_cpp():
    inc=VR/"include"
    src=[WORK/'sim/uart_test.cpp']
    src+=sorted(OBJ.glob('Vloop*.cpp'))+[inc/'verilated.cpp',inc/'verilated_threads.cpp']
    if os.name=='nt':
        finder=Path(os.environ["ProgramFiles(x86)"])/"Microsoft Visual Studio/Installer/vswhere.exe"
        vs=subprocess.check_output([finder,'-latest','-requires','Microsoft.VisualStudio.Component.VC.Tools.x86.x64',
            '-property','installationPath','-utf8']).decode('utf-8-sig').strip()
        vc=Path(vs)/"VC/Auxiliary/Build/vcvars64.bat"
        if not (Path(vs)/"VC/Auxiliary/Build/vcvars64.bat").is_file(): raise RuntimeError("MSVC x64 required")
        args=["cl","/nologo","/std:c++20","/EHsc","/O2","/bigobj","/MP6","/W0","/I.","/I"+str(inc),
            "/I"+str(inc/'vltstd'),"/D_CRT_SECURE_NO_WARNINGS","/DNOMINMAX","/Fe:loop.exe",*map(str,src)]
        (OBJ/'args.rsp').write_text(subprocess.list2cmdline(args[1:]))
        execute(f'cmd.exe /d /c call "{vc}" >nul && cl @args.rsp','compile.log',OBJ)
    else:
        execute(['c++','-std=c++20','-O3','-pthread','-I.','-I'+str(inc),'-I'+str(inc/'vltstd'),
                 *map(str,src),'-o','loop.exe'],'compile.log',OBJ)
    print("Compiled",flush=True)



if __name__ == "__main__":
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--bad-vector",action="store_true",
                    help="Expect failure after corrupting a private synthetic frame in a temporary RTL copy")
    available=["drive-crossover","drive-4130","drive-tuned","drive-stall","baseline","drive-stop","drive-trip","drive-limit","live","timeout","drive-s2","drive-hall",
               "drive-reset","drive-watchdog","inject","inject-run","s2"]
    ap.add_argument("--only",choices=available+["drive-run"],
                    help="Run a single scenario. drive-run is the optional long 800 rpm and retarget test")
    ap.add_argument("--with-long",action="store_true",help="Include the full 800 rpm trajectory alongside the default suite")
    args=ap.parse_args()
    if args.with_long and (args.only or args.bad_vector):
        ap.error("--with-long runs only the full suite")
    if args.with_long:
        available.insert(0,"drive-run")
    if args.bad_vector and args.only:
        ap.error("--bad-vector runs only the corrupted synthetic case")
    if args.bad_vector:
        OUT=OUT.parent/"uart_negative"
    check()
    OUT.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="j20v_",dir=os.getenv("BLDC_BUILD_ROOT")) as d:
        WORK = Path(d)
        OBJ = WORK/"obj"
        SIM = WORK/"sim"
        generate()
        compile_cpp()
        image = Path("firmware/base/build/ram.hex")
        (WORK/image).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(ROOT/image, WORK/image)
        def simulate(case):
            base=case=="baseline"
            here=WORK/("sim_"+case)
            here.mkdir()
            log="run.log" if base else case+".log"
            extra=["--bad-vector"] if args.bad_vector else ([] if base else ["--"+case])
            execute([str(OBJ/"loop.exe")]+extra,log,here)
            report=(OUT/log).read_text(encoding="utf8")
            marker=("PASS J-DRIVE negative" if args.bad_vector else
                    ("PASS J-DRIVE-2.1-TUNE, ITCM/UART" if base else "PASS SoC --"+case+" guard"))
            if marker not in report:
                raise SystemExit(case+": UART regression failed")
            print(report.strip().splitlines()[-1],flush=True)
            if base:
                write_trace(here/"soc_samples.txt",OUT,args.bad_vector)
            elif case=="live":
                shutil.copyfile(here/"live_samples.txt",OUT/"live_samples.txt")
            elif case.startswith("drive-"):
                write_drive_trace(here/"drive_samples.txt",OUT,case)
        from concurrent.futures import ThreadPoolExecutor
        cases=["baseline"] if args.bad_vector else ([args.only] if args.only else available)
        with ThreadPoolExecutor(max_workers=4) as pool:
            list(pool.map(simulate, cases))
        if "live" in cases:
            from soc_wave import write_live_trace
            write_live_trace(OUT/"live_samples.txt",OUT)
