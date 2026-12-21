#!/usr/bin/env python3
"""Check the complete PWM pair roster and the asynchronous trip regressions."""
from pathlib import Path
import hashlib
import json
import os
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'verification/pwm_conflicts'
RTL = ['rtl/bldc_pwm.sv', 'rtl/bldc_deadtime.sv', 'rtl/bldc_pwm_10khz.sv']
TESTS = {'trip': 'tb_pwm_trip_conflicts', 'matrix': 'tb_pwm_input_matrix'}
PORTS = ['clk_motor_i', 'rst_motor_ni', 'start_i', 'stop_i', 'break_async_i',
         'clear_trip_i', 'cfg_valid_i', 'rate_code_i', 'align_i', 'ccr_u_i',
         'ccr_v_i', 'ccr_w_i', 'dead_ticks_i', 'sync_rect_i', 'phase_cmd_i']


def digest(root, paths):
    return {name: hashlib.sha256((root/name).read_bytes()).hexdigest() for name in paths}


def roster(log):
    n = len(PORTS)
    for label, suffix in [('PAIR', ' idle mid end locked'), ('ORDER', '')]:
        rows = re.findall(r'^'+label+r' (\d+) (\d+)'+suffix+' PASS$', log, re.M)
        expected = [(str(i), str(j)) for i in range(n) for j in range(n)
                    if label == 'ORDER' or i <= j]
        if rows != expected:
            raise RuntimeError('missing, reordered or duplicate '+label+' cases')
    line = next(s for s in log.splitlines() if s.startswith('PASS matrix:'))
    values = {key: int(value) for key, value in re.findall(r'(\w+)=(\d+)', line)}
    if (tuple(values[k] for k in ('pairs', 'diagonal', 'orders', 'controls')) != (105, 15, 225, 192)
            or min(values[k] for k in ('checked_edges', 'commits', 'rejects', 'frames')) <= 0):
        raise RuntimeError('incomplete matrix')
    offers = re.findall(r'^ORDER_CFG accepted=(\d+) rejected=(\d+) blocked=(\d+)$', log, re.M)
    if len(offers) != 1 or sum(map(int, offers[0])) != 2 * 8 * n:
        raise RuntimeError('adjacent configuration coverage')
    values['adjacent_cfg'] = dict(zip(('accepted', 'rejected', 'blocked'), map(int, offers[0])))
    return values


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    summary = OUT/'summary.json'
    summary.write_text('{"status":"RUNNING"}\n', encoding='utf-8')
    inputs = RTL + ['sim/'+name+'.sv' for name in TESTS.values()] + ['sim/run_pwm_conflicts.py']
    before = digest(ROOT, inputs)
    header = (ROOT/RTL[-1]).read_text(encoding='utf-8').split(');', 1)[0]
    header = re.sub(r'//.*', '', header)
    names = re.findall(r'\b\w+_n?i\b', header)
    if names != PORTS:
        raise RuntimeError(f'update the PWM test and conflict table for ports {names}')
    with tempfile.TemporaryDirectory(prefix='bldc_matrix_') as temp:
        work = Path(temp)
        for path in inputs:
            shutil.copyfile(ROOT/path, work/Path(path).name)
        for key, top in TESTS.items():
            log = ''
            for command in (['iverilog', '-g2012', '-Wall', '-s', top, '-o', 'test.vvp',
                             *[Path(name).name for name in RTL], top+'.sv'], ['vvp', 'test.vvp']):
                p = subprocess.run(command, cwd=work, input=b'', stdout=subprocess.PIPE,
                                   stderr=subprocess.STDOUT, timeout=300,
                                   env=dict(os.environ, TMP='.', TEMP='.', TMPDIR='.'))
                log += p.stdout.decode(errors='replace').replace('\r', '')
                (OUT/(key+'.log')).write_text(log, encoding='utf-8')
                if p.returncode:
                    raise RuntimeError(log[-1200:])
            marker = 'PASS '+key+':'
            if marker not in log or re.search(r'^(FATAL|ERROR):', log, re.M):
                raise RuntimeError(f'{top}: missing PASS or failed check')
            print(next(line for line in log.splitlines() if line.startswith(marker)), flush=True)
            if key == 'matrix':
                stats = roster(log)
    if digest(ROOT, inputs) != before:
        raise RuntimeError('source changed during regression')
    evidence = [key+'.log' for key in TESTS]
    evidence += sorted(p.name for p in OUT.glob('before_*.log'))
    report = dict(status='PASS', ports=PORTS, coverage=stats, sha256=before,
                  evidence_sha256=digest(OUT, evidence))
    summary.write_text(json.dumps(report, indent=2)+'\n', encoding='utf-8')


if __name__ == '__main__':
    main()
