#!/usr/bin/env python3
"""Rebuild standalone PWM simulation evidence and/or rerun the 100 MHz fixture."""
from pathlib import Path
import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
REPORT = ROOT/'verification/pwm_fixed10k'
RTL = ['rtl/bldc_pwm.sv', 'rtl/bldc_deadtime.sv', 'rtl/bldc_pwm_10khz.sv']
SYN = ['syn/'+name for name in ('bldc_pwm_10khz_timing_top.sv', 'timer_pnr.sdc',
       'timer_pnr.cst', 'pwm_10khz.gprj', 'pwm_10khz.tcl')]
TESTS = [
    ('tb_pwm_fixed10k', '+wave', 'run.log', 'pwm_fixed10k.vcd', 'PASS: 10 kHz frames=58 measured_six_output_edge_intervals=108'),
    ('tb_pwm_config_commutation_limits', '+start_wave', 'config_commutation_limits.log',
     'pwm_cfg_start.vcd', 'PASS all steady bridge pulse widths'),
]


def hashes(root, names):
    return {name: hashlib.sha256((root/name).read_bytes()).hexdigest() for name in names}


def inspect_timing(d):
    tr = (d/'pwm_10khz.tr').read_text(encoding='utf-8').split('Note:Core Timing Report', 1)[1]
    resources = (d/'pwm_10khz.rpt.txt').read_text(encoding='utf-8')
    if not re.search(r'clk_motor\s+Base\s+10\.000\s+100\.000MHz', tr):
        raise RuntimeError('Missing 100 MHz motor clock')
    commands = re.findall(r'^\s*TC_\S+\s+(\S+)\s+(.+?)\s*$',
                          tr.split('3.8 Timing Constraints Report\n', 1)[1], re.M)
    expected = sorted(s.strip() for s in (ROOT/'syn/timer_pnr.sdc').read_text().splitlines()
                      if s.strip() and not s.lstrip().startswith('#'))
    if len(commands) != 8 or any(s != 'Actived' for s, _ in commands) or sorted(
            text for _, text in commands) != expected:
        raise RuntimeError('Missing, changed or inactive constraints')
    worst = {}
    for name in ('Setup', 'Hold', 'Recovery', 'Removal'):
        section = tr.split(name+' Paths Table\n', 1)[1].split('\n\n', 1)[0]
        worst[name] = float(re.search(r'^\s*1\s+(-?\d+\.\d+)\s+', section, re.M)[1])
    violations = {name: int(re.search('<Numbers of '+name+r' Violated Endpoints>:\s*(\d+)', tr)[1])
                  for name in ('Setup', 'Hold')}
    usage = {key: int(re.search(r'^\s*'+key+r'\s*\|\s*(\d+)/', resources, re.M)[1])
             for key in ('Logic', 'Register', '--Logic Register as FF')}
    if min(worst.values()) < 0 or any(violations.values()) or usage['Register'] < 280:
        raise RuntimeError(f'PWM STA failed: {worst}, {violations}, {usage}')
    return dict(clock_ns=10, worst_slack_ns=worst, violated_endpoints=violations,
                constraints_active=len(commands), resources_with_fixture=usage)


def route(gw, d, out):
    syn = d/'syn'
    for path in SYN:
        shutil.copyfile(ROOT/path, d/path)
    with (d/'console.log').open('wb') as log:
        proc = subprocess.run([gw, 'pwm_10khz.tcl'], cwd=syn, input=b'', stdout=log,
                              stderr=subprocess.STDOUT, timeout=420)
    data = (d/'console.log').read_bytes()
    if proc.returncode or b'ERROR ' in data:
        raise RuntimeError(data.decode(errors='replace')[-1800:])
    (out/'gowin.log').write_bytes(data.replace(str(d).encode(), b'BUILD'))
    for name in ('pwm_10khz.tr', 'pwm_10khz.rpt.txt'):
        (out/name).write_bytes((syn/'impl/pnr'/name).read_bytes().replace(str(d).encode(), b'BUILD'))
    return inspect_timing(out)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--gw-sh', help='Route the 100 MHz fixture before simulation. Without this only RTL tests run.')
    args = parser.parse_args()
    inputs = RTL + SYN + ['sim/'+x[0]+'.sv' for x in TESTS] + ['sim/run_pwm_checks.py']
    before = hashes(ROOT, inputs)
    with tempfile.TemporaryDirectory(prefix='pwm_10k_') as tmp:
        d = Path(tmp)
        for folder in ('rtl', 'sim', 'syn', 'out'):
            (d/folder).mkdir()
        for path in RTL:
            shutil.copyfile(ROOT/path, d/path)
        out = d/'out'
        if args.gw_sh:
            timing = route(args.gw_sh, d, out)
            print('PWM routed 100 MHz PASS', timing, flush=True)
        else:
            print('PWM RTL only. Archived timing and waveform evidence will not be overwritten.', flush=True)
        for top, flag, log, wave, marker in TESTS:
            tb = 'sim/'+top+'.sv'
            shutil.copyfile(ROOT/tb, d/tb)
            output = ''
            for cmd in (['iverilog','-g2012','-Wall','-s',top,'-o','test.vvp',*RTL,tb],
                        ['vvp','test.vvp',flag]):
                p = subprocess.run(cmd, cwd=d, input=b'', stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                   env=dict(os.environ, TMP='.', TEMP='.', TMPDIR='.'), timeout=300)
                output += p.stdout.decode(errors='replace').replace('\r','')
                if p.returncode:
                    raise RuntimeError(output[-1300:])
            if marker not in output or 'FATAL' in output or (d/wave).stat().st_size < 100:
                raise RuntimeError(output[-1300:])
            print(marker, flush=True)
            (out/log).write_text(output, encoding='utf-8')
            shutil.copyfile(d/wave, out/wave)
        if not args.gw_sh:
            return
        if before != hashes(ROOT, inputs):
            raise RuntimeError('Sources changed during build')
        summary = dict(status='PASS', scope='Standalone PWM RTL and GW5A-25A registered fixture',
                       sim=dict(tested_rates=[2500,2501,3656,3750,4999,5000], alignments=3,
                                checked_complete_frames=58, measured_final_output_periods=108,
                                system_clocks_per_period=10000,
                                recovery='fresh CLEAR required after START conflict or Break'),
                       timing=timing, sha256=before, evidence_sha256=hashes(out, sorted(p.name for p in out.iterdir())),
                       not_verified=['board PLL, pins and power stage', 'physical asynchronous shutdown latency'])
        REPORT.mkdir(parents=True, exist_ok=True)
        for path in out.iterdir():
            shutil.copyfile(path, REPORT/path.name)
        (REPORT/'summary.json').write_text(json.dumps(summary, indent=2)+'\n', encoding='utf-8')


if __name__ == '__main__':
    main()
