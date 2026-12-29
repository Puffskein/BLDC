"""Compile only the physical top, board adapter, actual BLDC core and its directed TB."""
from pathlib import Path
import argparse
import os
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vcd", type=Path, help="Optional VCD path, relative to current directory")
    args = parser.parse_args()
    sources = [
        "sim/tb_drive_io.sv",
        "board19/e203_primer25k_top.v",
        "rtl/boards/primer25k/bldc_board_io.sv",
    ] + [f"rtl/bldc/bldc_{unit}.sv" for unit in
         ("ads7866","adc_guard","core", "pwm_10khz", "pwm", "deadtime", "hall", "speed", "irq")]
    for tool in ("iverilog", "vvp"):
        if shutil.which(tool) is None:
            raise SystemExit(f"Missing {tool}. Install Icarus Verilog and check PATH.")
    options = []
    if args.vcd:
        args.vcd.parent.mkdir(parents=True, exist_ok=True)
        options.append("+VCD=" + args.vcd.resolve().as_posix())
    work = ROOT/'sim/build/drive_io'
    work.mkdir(parents=True,exist_ok=True)
    env = dict(os.environ, TMP='.', TEMP='.', TMPDIR='.')
    filelist = (work/'sources.f').relative_to(ROOT).as_posix()
    (ROOT/filelist).write_text('\n'.join(['sim/tb_pad_truth.sv',*sources])+'\n',encoding='ascii')
    for top in ('tb_pad_truth','tb_drive_io'):
        image = (work/(top+'.vvp')).relative_to(ROOT).as_posix()
        subprocess.run(['iverilog','-g2012','-Irtl/bldc','-s',top,'-o',image,'-f',filelist],
                       cwd=ROOT,env=env,check=True,input=b'',stdout=subprocess.PIPE)
        args=options if top=='tb_drive_io' else []
        result=subprocess.run(['vvp','-N',image,*args],cwd=ROOT,env=env,
                              stdout=subprocess.PIPE,text=True)
        print(result.stdout,end='')
        result.check_returncode()
        marker='PASS J-DRIVE IO' if top=='tb_drive_io' else 'PASS guarded pad'
        if result.stdout.count(marker)!=1 or 'ERROR:' in result.stdout:
            raise SystemExit('Simulation finished without pass marker')


if __name__ == "__main__":
    main()
