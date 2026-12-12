#!/usr/bin/env python3
"""Ubuntu/Windows isolated regression, including deliberate RTL mutations."""
from pathlib import Path
import hashlib
import json
import os
import shutil
import subprocess
import time

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / 'sim/build_timer'
REPORT = ROOT / 'verification/timer'
SOURCES = ['rtl/bldc_timer.sv', 'rtl/bldc_pwm.sv',
           'sim/bldc_timer_pwm_harness.sv', 'sim/tb_bldc_timer_pwm.sv']
MUTATIONS = [
    ('psc_off_by_one', 0, '(prescale_q == psc_active_q)', '(prescale_q != psc_active_q)'),
    ('center_duplicate_zero', 0, 'count_down_o && (count_o == 1)', 'count_down_o && (count_o == 0)'),
    ('old_arr_reload', 0, '? arr_next_i :', '? arr_active_o :'),
    ('center_compare_equal', 1, '(count_ext <= ccr_v_q)', '(count_ext < ccr_v_q)'),
    ('stop_applies_ccr', 1, '!stop_i && cfg_apply_i', 'cfg_apply_i'),
]


def execute(args, name, negative=False):
    env = dict(os.environ)
    if os.name == 'nt':
        env.update(TEMP='sim/build_timer', TMP='sim/build_timer', TMPDIR='sim/build_timer')
    start = time.monotonic()
    proc = subprocess.run(args, cwd=ROOT, env=env, input='', text=True,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=180)
    (REPORT / (name + '.log')).write_text(proc.stdout, encoding='utf-8')
    ok = (proc.returncode != 0 and 'CHECK ' in proc.stdout) if negative else proc.returncode == 0
    if not ok:
        raise RuntimeError(f'{name}: exit={proc.returncode}\n{proc.stdout}')
    return proc.stdout, round(time.monotonic() - start, 3)


def main():
    BUILD.mkdir(parents=True, exist_ok=True)
    REPORT.mkdir(parents=True, exist_ok=True)
    summary = REPORT / 'summary.json'
    summary.write_text('{"status":"RUNNING"}\n', encoding='utf-8')
    records = []
    try:
        for tool in ('iverilog', 'vvp'):
            if not shutil.which(tool):
                raise RuntimeError(f'Missing {tool}; Ubuntu: sudo apt install iverilog')
        execute(['iverilog', '-V'], 'iverilog_version')
        execute(['iverilog', '-g2012', '-Wall', '-s', 'tb_bldc_timer_pwm',
                 '-o', 'sim/build_timer/timer.vvp', *SOURCES], 'compile')
        for seed in (827765212, 20261210, 65535):
            output, seconds = execute(['vvp', 'sim/build_timer/timer.vvp', f'+SEED={seed}'], f'seed_{seed}')
            passes = [line for line in output.splitlines() if line.startswith('PASS:')]
            if len(passes) != 1:
                raise RuntimeError('Missing unique PASS marker')
            records.append(dict(case=f'seed_{seed}', result=passes[0], seconds=seconds))
            print(passes[0], flush=True)
        for name, index, old, new in MUTATIONS:
            source = (ROOT / SOURCES[index]).read_text(encoding='utf-8')
            if source.count(old) != 1:
                raise RuntimeError(f'{name}: mutation anchor must be unique')
            mutated = BUILD / f'{name}.sv'
            mutated.write_text(source.replace(old, new), encoding='utf-8')
            inputs = SOURCES.copy()
            inputs[index] = mutated.relative_to(ROOT).as_posix()
            executable = f'sim/build_timer/{name}.vvp'
            execute(['iverilog', '-g2012', '-Wall', '-s', 'tb_bldc_timer_pwm', '-o', executable, *inputs], name+'_compile')
            output, seconds = execute(['vvp', executable], name, negative=True)
            records.append(dict(case=name, result='PASS: intentional RTL defect detected',
                                evidence=output.splitlines()[-2:], seconds=seconds))
            print(f'PASS: mutation {name} detected', flush=True)
        tracked = SOURCES + ['sim/run_timer_checks.py', 'doc/BLDC_timer逐拍规格.md']
        result = dict(status='PASS', scope='isolated timer + PWM; core/CDC owner modeled by test driver',
                      runs=records,
                      not_proven=['post-route 100 MHz timing', 'core validation/CDC integration',
                                  'physical pulse integrity', 'power board',
                                  'full period with both PSC and ARR at maximum'],
                      sha256={p: hashlib.sha256((ROOT/p).read_bytes()).hexdigest() for p in tracked})
        summary.write_text(json.dumps(result, ensure_ascii=False, indent=2)+'\n', encoding='utf-8')
        print('TIMER/PWM REGRESSION PASS', flush=True)
    except Exception as exc:
        summary.write_text(json.dumps(dict(status='FAIL', error=str(exc), completed=records),
                                      ensure_ascii=False, indent=2)+'\n', encoding='utf-8')
        raise


if __name__ == '__main__':
    main()
