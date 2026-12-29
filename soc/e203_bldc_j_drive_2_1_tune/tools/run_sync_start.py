"""Synthetic, offline PWM + serial ADC + BREAK waveform, then native C replay."""
import argparse
import os
from pathlib import Path
import subprocess as sp

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'sim/build/sync_start'
ENV = dict(os.environ, TEMP=str(OUT), TMP=str(OUT), TMPDIR=str(OUT))


def run(cmd, data=b''):
    proc = sp.run(cmd, cwd=OUT, env=ENV, input=data, stdout=sp.PIPE,
                  stderr=sp.STDOUT, timeout=600)
    value = proc.stdout.decode('utf-8', 'replace').replace('\r\n', '\n')
    if proc.returncode:
        raise SystemExit(f'{cmd} exited {proc.returncode}\n{value}')
    return value


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--nominal', action='store_true', help='391 RTC ticks per decision')
    nominal = parser.parse_args().nominal
    OUT.mkdir(parents=True, exist_ok=True)
    files = ('bldc_pwm', 'bldc_pwm_10khz', 'bldc_deadtime', 'bldc_adc_guard',
             'bldc_cdc_sync', 'bldc_adc_sync', 'bldc_ads7866')
    run(['iverilog', '-g2012', '-Wall', '-s', 'tb_sync_start', '-o', 'test.vvp',
         *['../../../rtl/bldc/'+s+'.sv' for s in files], '../../../sim/tb_sync_start.sv'])
    rtl = run(['vvp', '-N', 'test.vvp'] + (['+nominal'] if nominal else []))
    if 'PASS sync_start:' not in rtl or 'ERROR:' in rtl:
        raise SystemExit(rtl)
    src = '../../../firmware/base/src'
    files = ['../../../sim/check_sync_start.c', src+'/motor_control.c']
    if os.name == 'nt' and not os.getenv('CC'):
        finder = Path(os.environ['ProgramFiles(x86)'])/'Microsoft Visual Studio/Installer/vswhere.exe'
        vs = run([str(finder), '-latest', '-requires', 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64',
                  '-property', 'installationPath', '-utf8']).strip().lstrip('\ufeff')
        vc = Path(vs)/'VC/Auxiliary/Build/vcvars64.bat'
        if not vc.is_file():
            raise RuntimeError('Need MSVC or set CC to a native GCC/Clang executable')
        run(f'cmd.exe /d /c call "{vc}" >nul && cl /nologo /std:c11 /W4 '
            f'/D_CRT_SECURE_NO_WARNINGS /I{src} {" ".join(files)} /Fe:check.exe')
    else:
        run([os.getenv('CC', 'cc'), '-std=c11', '-Wall', '-Wextra', '-I'+src,
             *files, '-o', 'check.exe'])
    host = run([str(OUT/'check.exe')], (OUT/'decisions.txt').read_bytes())
    if not host.startswith('PASS C sync_start:'):
        raise SystemExit(host)
    if nominal and rtl.count('decision_ns=') != 12:
        raise SystemExit('Missing nominal control instants')
    (OUT/('nominal.log' if nominal else 'run.log')).write_text(rtl+host, encoding='utf8')
    print(rtl+host, end='')


if __name__ == '__main__':
    main()
