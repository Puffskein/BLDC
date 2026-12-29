"""Offline Icarus tests for the STA1 PWM commit and link release logic."""
import os
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def main():
    out = ROOT / 'sim/build/boundaries'
    out.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ, TMP='.', TEMP='.', TMPDIR='.')
    sources = sorted(p.relative_to(ROOT).as_posix() for p in (ROOT/'rtl/bldc').glob('*.sv'))
    logs = []
    for name in ('cfg_boundary', 'link_release'):
        top = 'tb_' + name
        image = (out / (top + '.vvp')).relative_to(ROOT).as_posix()
        subprocess.run(['iverilog', '-g2012', '-Irtl/bldc', '-s', top, '-o', image,
                        *sources, 'sim/' + top + '.sv'], cwd=ROOT, env=env, check=True, input=b'', stdout=subprocess.PIPE)
        result = subprocess.run(['vvp', '-N', image], cwd=ROOT, env=env, timeout=60,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        print(result.stdout, end='')
        result.check_returncode()
        if result.stdout.count('PASS ' + name + ':') != 1 or 'ERROR:' in result.stdout:
            raise SystemExit('Failed ' + top)
        logs.append(result.stdout)
    (out/'boundaries.log').write_text(''.join(logs), encoding='utf-8')


if __name__ == '__main__':
    main()
