"""Offline RTL -> host C replay. No board, register bus or CPU timing model."""
import csv
import os
from pathlib import Path
import subprocess as sp

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'sim/build/limit_replay'
ENV = dict(os.environ, TEMP=str(OUT), TMP=str(OUT), TMPDIR=str(OUT))


def run(cmd, data=b''):
    return sp.run(cmd, cwd=OUT, env=ENV, input=data, stdout=sp.PIPE,
                  check=True).stdout.decode('utf-8', 'replace').replace('\r\n', '\n')


def controller_waveform():
    """Plot the native C results on a nominal control-tick axis, separate from RTL time."""
    with (OUT/'limit_replay.csv').open(encoding='utf8', newline='') as f:
        rows = list(csv.DictReader(f))
    states = {'STARTUP': 2, 'RAMP': 3, 'FAULT': 5}
    step_ns = 391 * 25600  # MC_PERIOD CLINT ticks, 20 MHz / 512
    fields = {key: chr(65+i) for i, key in enumerate(rows[0])}
    with (OUT/'limit_control.vcd').open('w', encoding='ascii', newline='\n') as f:
        f.write('$comment Synthetic C replay. Independent scenarios joined in order. $end\n'
                '$timescale 1ns $end\n$scope module replay $end\n')
        for key, symbol in fields.items():
            f.write(f'$var wire 32 {symbol} {key} [31:0] $end\n')
        f.write('$upscope $end\n$enddefinitions $end\n')
        for i, row in enumerate(rows):
            f.write(f'#{i * step_ns}\n')
            for key, symbol in fields.items():
                v = states[row[key]] if key == 'state' else int(row[key])
                f.write(f'b{v & 0xffffffff:b} {symbol}\n')
        f.write(f'#{len(rows) * step_ns}\n')


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    run(['iverilog', '-g2012', '-Wall', '-s', 'tb_limit_replay', '-o', 'guard.vvp',
         '../../../rtl/bldc/bldc_adc_guard.sv', '../../../sim/tb_limit_replay.sv'])
    rtl = run(['vvp', '-N', 'guard.vvp'])
    if 'PASS guard export' not in rtl or 'ERROR:' in rtl:
        raise SystemExit(rtl)
    src = '../../../firmware/base/src'
    files = ['../../../sim/test_limit_replay.c', src+'/motor_control.c']
    if os.name == 'nt' and not os.getenv('CC'):
        finder = Path(os.environ['ProgramFiles(x86)'])/'Microsoft Visual Studio/Installer/vswhere.exe'
        vs = run([str(finder), '-latest', '-requires', 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64',
                  '-property', 'installationPath', '-utf8']).strip().lstrip('\ufeff')
        vc = Path(vs)/'VC/Auxiliary/Build/vcvars64.bat'
        if not vc.is_file():
            raise RuntimeError('Need MSVC or set CC to a native GCC/Clang executable')
        run(f'cmd.exe /d /c call "{vc}" >nul && cl /nologo /std:c11 /W4 '
            f'/D_CRT_SECURE_NO_WARNINGS /I{src} {" ".join(files)} /Fe:replay.exe')
    else:
        run([os.getenv('CC', 'cc'), '-std=c11', '-Wall', '-Wextra', '-I'+src,
             *files, '-o', 'replay.exe'])
    log = run([str(OUT/'replay.exe')], (OUT/'guard.txt').read_bytes())
    if not log.splitlines()[-1].startswith('PASS native replay'):
        raise SystemExit(log)
    (OUT/'limit_replay.csv').write_text(log[:log.rindex('PASS native replay')], encoding='utf8')
    controller_waveform()
    (OUT/'run.log').write_text(rtl+log, encoding='utf8')
    print(rtl+log, end='')


if __name__ == '__main__':
    main()
