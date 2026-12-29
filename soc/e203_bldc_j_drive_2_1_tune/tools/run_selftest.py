"""Exercise the isolated synthetic self-test via ICB. No serial or device access."""
import os
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'sim/build/selftest'

# GTKWave trace formats: hexadecimal, unsigned decimal and binary.
TRACES = [
    (28, 'busy zero_start calibrated sample_valid'),
    (24, 'state step raw_u raw_v raw_w peak level'),
    (28, 'capture ack test_trip done fail'),
    (22, 'actions test_stat'),
    (28, 'pwm_locked live_frame live_cal live_trip'),
    (24, 'live_peak'),
]


def make_preset():
    """Use Icarus' exact signal ranges and check the visible guard decisions."""
    signals, names, values = {}, {}, {}
    observed = []
    with (OUT / 'selftest.vcd').open(encoding='ascii') as vcd:
        for line in vcd:
            line = line.strip()
            if line.startswith('$var '):
                _, _, _, symbol, name, *rest = line.split()
                signals[name] = name + ''.join(rest[:-1])
                names[symbol] = name
            elif line.startswith('#'):
                if values.get('capture') == '1':
                    obs = tuple(int(values[key], 2) for key in ('step', 'peak', 'level', 'test_trip'))
                    if not observed or observed[-1] != obs:
                        observed.append(obs)
            elif names and line and line[0] in '01xzb':
                value, symbol = line[1:].split() if line[0] == 'b' else (line[0], line[1:])
                values[names[symbol]] = value
    if observed != [(0, 159, 0, 0), (1, 160, 1, 0), (2, 240, 2, 0),
                    (3, 0, 0, 0), (4, 600, 3, 1), (5, 0, 3, 1)]:
        raise SystemExit(f'Unexpected VCD decisions: {observed}')
    preset = ['[dumpfile] "selftest.vcd"']
    for fmt, group in TRACES:
        preset.append(f'@{fmt}')
        preset.extend('tb_selftest.' + signals[name] for name in group.split())
    (OUT / 'selftest.gtkw').write_text('\n'.join(preset) + '\n', encoding='ascii', newline='\n')


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ, TEMP='.', TMP='.', TMPDIR='.')
    rtl = '../../../rtl/bldc/'
    subprocess.run(['iverilog', '-g2012', '-Wall', '-I' + rtl, '-s', 'tb_selftest',
                    '-o', 'selftest.vvp', rtl + 'bldc_ads7866.sv', rtl + 'bldc_adc_guard.sv',
                    rtl + 'bldc_regs.sv', '../../../sim/tb_selftest.sv'],
                   cwd=OUT, input=b'', stdout=subprocess.PIPE, env=env, check=True)
    p = subprocess.run(['vvp', '-N', 'selftest.vvp'], cwd=OUT, env=env,
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    print(p.stdout, end='')
    if p.returncode or 'PASS SELFTEST:' not in p.stdout or 'ERROR:' in p.stdout:
        raise SystemExit('ICB self-test regression failed')
    make_preset()
    result = 'PASS VCD: six captured (step, peak, level, trip) tuples and GTKWave signal names\n'
    (OUT / 'run.log').write_text(p.stdout + result, encoding='utf8')
    print(result + 'Waves and log in sim/build/selftest')


if __name__ == '__main__':
    main()
