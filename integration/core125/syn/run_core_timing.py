#!/usr/bin/env python3
"""Static timing for the standalone motor core. No board or programmer access."""
from pathlib import Path
import argparse
import hashlib
import json
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / 'verification/core/timing'
RTL = ['rtl/' + f for f in ('bldc_core.sv', 'bldc_defs.svh', 'bldc_hall.sv', 'bldc_speed.sv', 'bldc_irq.sv',
                             'bldc_pwm_10khz.sv', 'bldc_pwm.sv', 'bldc_deadtime.sv')]
SOURCES = RTL + ['syn/' + f for f in ('core.gprj', 'core.tcl', 'bldc_core_timing_top.sv',
                                      'timer_pnr.cst', 'timer_pnr.sdc', 'run_core_timing.py')]


def hashes(base, paths):
    return {p: hashlib.sha256((base / p).read_bytes()).hexdigest() for p in paths}


def project(mhz):
    if not 100 <= mhz <= 200:
        raise ValueError('Expected an integer test frequency of 100..200 MHz')
    sdc = (ROOT/'syn/timer_pnr.sdc').read_text().replace(
        '100 MHz', f'{mhz} MHz').replace('10.000', f'{1000/mhz:.3f}')
    xml = (ROOT/'syn/core.gprj').read_text().replace('<File path="timer.sdc"', '''<File path="bldc_core_timing_top.sv" type="file.verilog" enable="1"/>
    <File path="timer_pnr.cst" type="file.cst" enable="1"/>
    <File path="timer_pnr.sdc"''')
    tcl = (ROOT/'syn/core.tcl').read_text().replace('frequency 100', f'frequency {mhz}').replace(
        '-top_module bldc_core', '-top_module bldc_core_timing_top').replace('run syn', '''set_option -use_cpu_as_gpio 1
set_option -timing_driven 1
set_option -correct_hold_violation 0
set_option -gen_text_timing_rpt 1
set_option -gen_sdf 1
run all''')
    return {'timer_pnr.sdc': sdc, 'core.gprj': xml, 'core.tcl': tcl}


def inspect(folder, mhz):
    """Check the real post-route report, not an estimated synthesis Fmax."""
    timing = (folder/'core.tr').read_text(encoding='utf-8').split('Note:Core Timing Report', 1)[1]
    resources = (folder/'core.rpt.txt').read_text(encoding='utf-8')
    expected = sorted(x.strip() for x in project(mhz)['timer_pnr.sdc'].splitlines()
                      if x.strip() and not x.lstrip().startswith('#'))
    entries = re.findall(r'^\s*TC_\S+\s+(\S+)\s+(.+?)\s*$', timing.split(
        '3.8 Timing Constraints Report\n', 1)[1], re.M)
    if any(state != 'Actived' for state, _ in entries) or sorted(x for _, x in entries) != expected:
        raise ValueError('Missing, inactive or unexpected constraints')
    if [x for x in expected if x.startswith('set_false_path')] != [
            'set_false_path -from [get_ports {rst_motor_ni}]']:
        raise ValueError('Unexpected timing exception')
    clocks = re.findall(r'^\s*\d+\s+(\S+)\s+Base\s+([\d.]+)\s+', timing.split(
        '2.2 Clock Summary\n')[1].split('2.3 Max Frequency Summary\n')[0], re.M)
    if clocks != [('clk_motor', f'{1000/mhz:.3f}')]:
        raise ValueError('Wrong or missing clock')
    fmax = float(re.search(r'clk_motor\s+[\d.]+\(MHz\)\s+([\d.]+)\(MHz\)', timing)[1])
    def number(field):
        return int(re.search('<Numbers of ' + field + r'>:\s*(\d+)', timing)[1])
    def slack(section):
        body = timing.split(section + ' Paths Table\n', 1)[1].split('\n\n', 1)[0]
        row = re.search(r'^\s*1\s+(-?\d+\.\d+)\s+(\S+)\s+(\S+)', body, re.M)
        return dict(ns=float(row[1]), source=row[2], destination=row[3])
    setup, hold = slack('3.1.1 Setup'), slack('3.1.2 Hold')
    bad_setup, bad_hold = number('Setup Violated Endpoints'), number('Hold Violated Endpoints')
    regs = int(re.search(r'^\s*Register\s*\|\s*(\d+)/', resources, re.M)[1])
    logic = int(re.search(r'^\s*Logic\s*\|\s*(\d+)/', resources, re.M)[1])
    pulse = timing.split('3.2 Minimum Pulse Width Table\n')[1].split('3.3 Timing Report')[0]
    minimum = min(map(float, re.findall(r'^\s*\d+\s+(-?\d+\.\d+)\s+', pulse, re.M)))
    if regs < 500 or number('Endpoints Analyzed') < regs:
        raise ValueError('Incomplete fixture or timing coverage')
    ok = (not bad_setup and not bad_hold and min(setup['ns'], hold['ns'], minimum) >= 0
          and fmax >= round(1000 / round(1000/mhz, 3), 3))
    return dict(status='PASS' if ok else 'FAIL', target_mhz=mhz, fmax_mhz=fmax,
                scope='GW5A-25A registered core fixture only, no board PLL or bus CDC',
                logic_with_fixture=logic, registers_with_fixture=regs, constraints=len(entries),
                setup=setup, hold=hold, min_pulse_slack_ns=minimum,
                setup_violations=bad_setup, hold_violations=bad_hold)


def check(mhz, gw=None):
    directory = BUILD / str(mhz)
    summary = directory/'summary.json'
    if gw:
        directory.mkdir(parents=True, exist_ok=True)
        summary.write_text('{"status":"RUNNING"}\n', encoding='utf-8')
        # Use a short ASCII temp path. Keep the board programming files out of the project.
        with tempfile.TemporaryDirectory(prefix='bldc_sta_') as temp:
            d = Path(temp)
            if not str(d).isascii():
                raise RuntimeError('Point TEMP/TMP/TMPDIR to an ASCII path for Gowin')
            for src in SOURCES:
                (d/src).parent.mkdir(exist_ok=True)
                shutil.copyfile(ROOT/src, d/src)
            for name, text in project(mhz).items():
                (d/'syn'/name).write_text(text, encoding='utf-8')
            log = d/'console.log'
            with log.open('wb') as out:
                proc = subprocess.run([gw, 'core.tcl'], cwd=d/'syn', input=b'',
                                      stdout=out, stderr=subprocess.STDOUT, timeout=360)
            for name in ('timer_pnr.sdc', 'core.gprj', 'core.tcl', 'impl/pnr/core.tr',
                         'impl/pnr/core.rpt.txt', '../console.log'):
                src = d/'syn'/name
                if not src.exists():
                    raise RuntimeError('Gowin did not generate ' + name + '\n' +
                                       log.read_text(errors='replace')[-1200:])
                # Strip machine-specific temp paths from this public evidence.
                (directory/src.name).write_bytes(src.read_bytes().replace(str(d).encode(), b'BUILD').replace(d.as_posix().encode(), b'BUILD'))
            if proc.returncode or b'ERROR ' in log.read_bytes():
                raise RuntimeError('Gowin failed, see ' + str(directory/'console.log'))
        result = inspect(directory, mhz)
        result['sha256'] = hashes(ROOT, SOURCES)
        result['evidence_sha256'] = hashes(directory, ['core.tr', 'core.rpt.txt', 'timer_pnr.sdc',
                                                       'core.gprj', 'core.tcl', 'console.log'])
        summary.write_text(json.dumps(result, indent=2)+'\n', encoding='utf-8')
    else:
        result = json.loads(summary.read_text(encoding='utf-8'))
        if result.get('sha256') != hashes(ROOT, SOURCES):
            raise RuntimeError(f'{mhz} MHz STA missing or stale, rerun with --gw-sh')
        if result['evidence_sha256'] != hashes(directory, result['evidence_sha256']):
            raise RuntimeError('Modified timing report')
        if any(result[k] != v for k, v in inspect(directory, mhz).items()):
            raise RuntimeError('Summary differs from post-route STA report')
    print(f"{'ROUTED' if gw else 'ARCHIVED'} STA {mhz} MHz {result['status']} "
          f"setup={result['setup']['ns']:+.3f} ns hold={result['hold']['ns']:+.3f} ns "
          f"violations={result['setup_violations']}/{result['hold_violations']}", flush=True)
    return result['status'] == 'PASS'


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--gw-sh', help='Run fresh routing with this gw_sh executable')
    parser.add_argument('--mhz', nargs='+', type=int, default=[100])
    args = parser.parse_args()
    results = [check(m, args.gw_sh) for m in args.mhz]
    raise SystemExit(0 if all(results) else 1)
