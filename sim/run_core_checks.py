#!/usr/bin/env python3
"""Run the timing preflight first, then isolated Icarus motor regressions."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
REPORT = ROOT/'verification/core'
sys.path.insert(0, str(ROOT/'syn'))
import run_core_timing as sta

# A faster RTL clock only tests clock-count invariants. Actual timing comes
# from Gowin STA. Only the nominal 10 ns simulation checks a 10 kHz carrier.
CASES = [
    ('hall', 'tb_bldc_hall', [], 'PASS Hall:'),
    ('core_100', 'tb_bldc_core', [], 'PASS core: DT_W=12 period_ns=10'),
    ('core_125_cycles', 'tb_bldc_core', ['-Ptb_bldc_core.HALF_NS=4'], 'PASS core: DT_W=12 period_ns=8'),
    ('core_dt8', 'tb_bldc_core', ['-Ptb_bldc_core.DT_W=8'], 'PASS core: DT_W=8 period_ns=10'),
    ('pwm_config', 'tb_pwm_config_commutation_limits', [], 'PASS all steady bridge pulse widths'),
    ('pwm_frames', 'tb_pwm_fixed10k', [], 'PASS: 10 kHz frames='),
]
INPUTS = sta.RTL + sorted({f'sim/{top}.sv' for _, top, _, _ in CASES}) + [
    'sim/run_core_checks.py', 'syn/run_core_timing.py']


def simulate():
    (REPORT/'sim').mkdir(parents=True, exist_ok=True)
    summary = REPORT/'sim/summary.json'
    summary.write_text('{"status":"RUNNING"}\n', encoding='utf-8')
    records = {}
    with tempfile.TemporaryDirectory(prefix='bldc_core_') as temp:
        root = Path(temp)
        for name in INPUTS:
            shutil.copyfile(ROOT/name, root/Path(name).name)
        sources = [Path(f).name for f in sta.RTL if f.endswith('.sv')]
        env = dict(os.environ, TMP='.', TEMP='.', TMPDIR='.')
        for name, top, params, marker in CASES:
            log = REPORT/'sim'/(name+'.log')
            output = ''
            for command in (['iverilog', '-g2012', '-Wall', '-s', top, *params, '-o', 'test.vvp',
                             *sources, top+'.sv'], ['vvp', 'test.vvp']):
                p = subprocess.run(command, cwd=temp, env=env, input=b'', stdout=subprocess.PIPE,
                                   stderr=subprocess.STDOUT, timeout=180)
                output += p.stdout.decode(errors='replace').replace('\r', '')
                log.write_text(output, encoding='utf-8')
                if p.returncode:
                    raise RuntimeError(name + ':\n' + output[-1000:])
            lines = [line for line in output.splitlines() if line.startswith(marker)]
            if len(lines) != 1 or 'FATAL' in output:
                raise RuntimeError('Missing or ambiguous PASS in ' + str(log))
            records[name] = lines[0]
            print(name, lines[0], flush=True)
    result = dict(status='PASS', scope='Motor-domain RTL only. No E203, CDC, PLL or board.',
                  runs=records, sha256=sta.hashes(ROOT, INPUTS),
                  evidence_sha256=sta.hashes(REPORT/'sim', [k+'.log' for k in records]))
    summary.write_text(json.dumps(result, indent=2)+'\n', encoding='utf-8')


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--gw-sh', help='Run fresh Gowin PnR instead of checking archived STA')
    parser.add_argument('--mhz', type=int, nargs='+',
                        help='Required STA targets. Default 100 and 120 MHz. Always includes 100 MHz.')
    parser.add_argument('--rtl-only', action='store_true', help='Explicitly skip timing checks')
    args = parser.parse_args()
    if args.rtl_only:
        if args.gw_sh or args.mhz:
            parser.error('Choose --rtl-only or a timing check')
        print('STA SKIPPED: RTL simulation only', flush=True)
    else:
        targets = args.mhz if args.mhz else [120]
        outcomes = [sta.check(m, args.gw_sh) for m in dict.fromkeys([100, *targets])]
        if not all(outcomes):
            raise SystemExit('Timing preflight failed. Use --rtl-only to run simulations separately.')
    simulate()
    print('PASS: motor-domain functional regression')


if __name__ == '__main__':
    main()
