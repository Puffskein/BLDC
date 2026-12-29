"""Exercise the actual ADC timing blocks on synthetic PWM boundaries."""
import os
from pathlib import Path
import subprocess


def main():
    root = Path(__file__).resolve().parents[1]
    out = root / 'sim/build/sync_edges'
    out.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ, TEMP='.', TMP='.', TMPDIR='.')
    rtl = ['cdc_sync', 'adc_sync', 'ads7866', 'adc_guard']
    exe = 'edges.vvp'
    sources = [f'../../../rtl/bldc/bldc_{name}.sv' for name in rtl]
    subprocess.run(['iverilog', '-g2012', '-Wall', '-s', 'tb_sync_edges', '-o', exe,
                    *sources, '../../../sim/tb_sync_edges.sv'],
                   cwd=out, env=env, input=b'', stdout=subprocess.PIPE, check=True)

    with (out / 'run.log').open('w', encoding='utf8', newline='\n') as log:
        for phase in (0, 1, 5, 9, 10, 17, 29, 37, 49):
            args = ['vvp', '-N', exe, f'+phase={phase}']
            if phase == 0:
                args.append('+faults')
            result = subprocess.run(args, cwd=out, env=env, text=True, timeout=60,
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            print(result.stdout, end='', flush=True)
            log.write(result.stdout)
            result.check_returncode()
            if (f'PASS sweep phase={phase} ns' not in result.stdout or
                    'ERROR:' in result.stdout or
                    (phase == 0 and 'PASS reset, fresh sampling' not in result.stdout)):
                raise SystemExit(f'Incomplete ADC phase/fault test at {phase} ns')


if __name__ == '__main__':
    main()
