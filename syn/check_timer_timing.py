#!/usr/bin/env python3
"""Fail closed on missing/violated Gowin post-route timing or inactive constraints."""
from pathlib import Path
import hashlib
import json
import re

ROOT = Path(__file__).resolve().parents[1]
REPORT = ROOT/'verification/timer/pnr'


def inspect(report=REPORT):
    timing_file = report/'impl/pnr/timer.tr'
    resource_file = report/'impl/pnr/timer.rpt.txt'
    timing = timing_file.read_text(encoding='utf-8')
    timing = timing.split('Note:Core Timing Report', 1)[1]
    resource = resource_file.read_text(encoding='utf-8')

    def number(label):
        found = re.search(r'<' + re.escape(label) + r'>:\s*(\d+)', timing)
        if not found:
            raise RuntimeError('Missing STA field: '+label)
        return int(found.group(1))

    if number('Numbers of Setup Violated Endpoints') or number('Numbers of Hold Violated Endpoints'):
        raise RuntimeError('Setup/hold violated endpoints are nonzero')
    paths = number('Numbers of Paths Analyzed')
    endpoints = number('Numbers of Endpoints Analyzed')
    if paths < 264 or endpoints < 264:
        raise RuntimeError('Insufficient analysis coverage for 264 fixture registers')

    def first_path(section, following):
        text = timing.split(section+'\n', 1)[1].split(following+'\n', 1)[0]
        match = re.search(r'^\s*1\s+(-?\d+\.\d+)\s+(\S+)\s+(\S+)', text, re.M)
        if not match:
            raise RuntimeError('Missing worst path: '+section)
        return dict(slack_ns=float(match.group(1)), source=match.group(2), destination=match.group(3))

    setup = first_path('3.1.1 Setup Paths Table', '3.1.2 Hold Paths Table')
    hold = first_path('3.1.2 Hold Paths Table', '3.1.3 Recovery Paths Table')
    if min(setup['slack_ns'], hold['slack_ns']) < 0:
        raise RuntimeError('Negative worst path slack')
    clocks = timing.split('2.2 Clock Summary\n',1)[1].split('2.3 Max Frequency Summary\n',1)[0]
    clock_rows = re.findall(r'^\s*\d+\s+(.+)$', clocks, re.M)
    if len(clock_rows)!=1 or not re.search(r'^clk_motor\s+Base\s+10\.000\s+100\.000MHz', clock_rows[0]):
        raise RuntimeError('Expected exactly one 10 ns base clock')
    fmax = re.search(r'clk_motor\s+100\.000\(MHz\)\s+(\d+\.\d+)\(MHz\)',timing)
    if not fmax or float(fmax.group(1))<100:
        raise RuntimeError('Missing/insufficient routed Fmax')
    constraints = timing.split('3.8 Timing Constraints Report\n',1)[1]
    actual = re.findall(r'^\s*TC_\S+\s+(\S+)\s+(.+?)\s*$',constraints,re.M)
    expected = [line.strip() for line in (ROOT/'syn/timer_pnr.sdc').read_text().splitlines()
                if line.strip() and not line.lstrip().startswith('#')]
    if len(actual)!=len(expected) or any(state!='Actived' for state,_ in actual):
        raise RuntimeError('Missing or inactive timing constraints')
    if {cmd for _,cmd in actual} != set(expected):
        raise RuntimeError('Applied constraints do not match delivered SDC')
    if [cmd for _,cmd in actual if cmd.startswith('set_false_path')] != ['set_false_path -from [get_ports {rst_motor_ni}]']:
        raise RuntimeError('Unexpected false path exception')
    resource_values={}
    for name in ('Logic','Register','CLS','I/O Port'):
        found=re.search(r'^\s*'+re.escape(name)+r'\s*\|\s*(\d+)/',resource,re.M)
        if not found: raise RuntimeError('Missing resource '+name)
        resource_values[name]=int(found.group(1))
    if resource_values['Register']!=264:
        raise RuntimeError('Unexpected register count; check that timer/PWM and fixture remain intact')
    # The Education netlist is encrypted; check placed instance names in SDF.
    sdf=(report/'impl/pnr/timer.sdf').read_text(encoding='utf-8').replace('\\/', '/')
    if 'dut/timer/' not in sdf or 'dut/pwm/' not in sdf:
        raise RuntimeError('Missing DUT hierarchy in routed SDF')
    pulse=timing.split('3.2 Minimum Pulse Width Table\n',1)[1].split('3.3 Timing Report By Analysis Type\n',1)[0]
    pulse_slacks=[float(x) for x in re.findall(r'^\s*\d+\s+(-?\d+\.\d+)',pulse,re.M)]
    if not pulse_slacks or min(pulse_slacks)<0:
        raise RuntimeError('Missing or negative clock minimum-pulse-width slack')
    return dict(status='PASS',setup=setup,hold=hold,routed_fmax_mhz=float(fmax.group(1)),
                analyzed_paths=paths,analyzed_endpoints=endpoints,
                setup_violated_endpoints=0,hold_violated_endpoints=0,
                active_constraints=len(actual),resources=resource_values,clock_pulse_slack_ns=min(pulse_slacks),
                setup_corner=re.search(r'<Setup Delay Model>:(.+)',timing).group(1).strip(),
                hold_corner=re.search(r'<Hold Delay Model>:(.+)',timing).group(1).strip(),
                not_proven=['full BLDC/PLL/CDC/board timing','asynchronous reset recovery/removal',
                            'physical output pulse integrity','hardware operation'],
                sha256={str(p.relative_to(ROOT)):hashlib.sha256(p.read_bytes()).hexdigest()
                        for p in (timing_file,resource_file,ROOT/'syn/timer_pnr.sdc',Path(__file__).resolve())})


def main():
    path=REPORT/'timing_summary.json'
    path.write_text('{"status":"RUNNING"}\n',encoding='utf-8')
    try:
        result=inspect()
    except Exception as exc:
        path.write_text(json.dumps(dict(status='FAIL',error=str(exc)),indent=2)+'\n',encoding='utf-8')
        raise
    path.write_text(json.dumps(result,indent=2)+'\n',encoding='utf-8')
    print(f"ROUTED TIMING PASS: setup {result['setup']['slack_ns']:+.3f} ns; hold {result['hold']['slack_ns']:+.3f} ns; Fmax {result['routed_fmax_mhz']:.3f} MHz")


if __name__=='__main__':
    main()
