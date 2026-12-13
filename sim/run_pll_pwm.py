#!/usr/bin/env python3
"""Standalone Primer 25K PLLA -> PWM. Does not build the E203 project."""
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
OUT = ROOT / 'verification/pll_pwm'
RTL = ['rtl/primer25k/bldc_pll_25k.v', 'rtl/primer25k/bldc_pwm_25k.sv',
       'rtl/bldc_pwm_10khz.sv', 'rtl/bldc_pwm.sv', 'rtl/bldc_deadtime.sv']
TB = 'sim/primer25k/tb_bldc_pwm_25k.sv'
MODEL = 'sim/primer25k/plla_fault_model.v'
SYN = ['syn/' + n for n in ('pwm_25k.gprj', 'pwm_25k.tcl', 'pwm_25k.sdc',
                            'pwm_25k.cst', 'bldc_pwm_25k_timing_top.sv')]
RUNNER = 'sim/run_pll_pwm.py'


def hashes(root, names):
    return {name: hashlib.sha256((root/name).read_bytes()).hexdigest() for name in names}


def run(args, path, log, limit):
    with log.open('wb') as sink:
        proc = subprocess.run(args, cwd=path, input=b'', stdout=sink, stderr=subprocess.STDOUT,
                              env=dict(os.environ, TEMP='.', TMP='.', TMPDIR='.') if args[0] in
                              ('iverilog', 'vvp') else None, timeout=limit)
    output = log.read_text(errors='replace')
    if proc.returncode or re.search(r'^\s*(ERROR|FATAL)\b', output, re.M):
        raise RuntimeError(output[-2000:] or str(args))
    return output


def simulate(d, evidence, lib):
    model = 'GOWIN' if lib else 'FAULT_INJECTION'
    compiler = ['iverilog', '-g2012', '-s', 'tb_bldc_pwm_25k', '-o', 'test.vvp']
    if lib:
        compiler += ['-DGOWIN_PLLA']
    else:
        compiler += ['-Wall']
    run(compiler + RTL + [TB, str(lib) if lib else MODEL], d, evidence/'compile.log', 90)
    output = run(['vvp', '-n', 'test.vvp', '+wave'], d, evidence/'sim.log', 600)
    if f'PASS pll_pwm: model={model} frames=9 intervals=18 releases=3' not in output:
        raise RuntimeError(output[-1800:])
    for rate, alignment in [(5000, 0), (3750, 2), (2500, 1)]:
        if f'PASS frame: K={rate} align={alignment} steps={2*rate} ticks=10000 frame_ns=100000' not in output:
            raise RuntimeError('missing rate/align evidence')
    if (d/'pll_pwm.vcd').stat().st_size < 1000:
        raise RuntimeError('missing waveform window')
    shutil.copyfile(d/'pll_pwm.vcd', evidence/'pll_pwm.vcd')
    print(output.strip(), flush=True)
    return dict(model=model, model_sha256=hashlib.sha256(lib.read_bytes()).hexdigest() if lib else None,
                frames=9, intervals=18, releases=3, ticks_per_frame=10000, reference_hz=50000000,
                fault='override LOCK between motor edges' if lib else 'LOCK pulse with all clocks stopped')


def inspect_sta(folder):
    text = (folder/'pwm_25k.tr').read_text(encoding='utf-8').split('Note:Core Timing Report', 1)[1]
    rpt = (folder/'pwm_25k.rpt.txt').read_text(encoding='utf-8')
    expected = sorted(x.strip() for x in (ROOT/'syn/pwm_25k.sdc').read_text().splitlines()
                      if x.strip() and not x.strip().startswith('#'))
    got = re.findall(r'^\s*TC_\S+\s+(\S+)\s+(.+?)\s*$', text, re.M)
    if len(got) != 12 or any(status != 'Actived' for status, _ in got) or sorted(c for _, c in got) != expected:
        raise RuntimeError('SDC commands missing or changed')
    clocks = {'ref50': ('Base', '20.000', '50.000', 'clk50_i'),
              'sys18': ('Generated', '55.556', '18.000', 'dut/u_clk/pll/CLKOUT0'),
              'motor100': ('Generated', '10.000', '100.000', 'dut/u_clk/pll/CLKOUT1')}
    for name, (kind, period, freq, pin) in clocks.items():
        if not any([name, kind, period, freq+'MHz'] == line.split()[1:5] and line.rstrip().endswith(pin)
                   for line in text.splitlines()):
            raise RuntimeError('wrong PLLA output: '+name)
    table = {k: k+' Paths Table' for k in ('Setup', 'Hold', 'Recovery', 'Removal')}
    table['MinPulse'] = '3.2 Minimum Pulse Width Table'
    slack = {}
    for key, heading in table.items():
        section = text.split(heading+'\n', 1)[1].split('\n\n', 1)[0]
        slack[key] = float(re.search(r'^\s*1\s+(-?\d+\.\d+)\s+', section, re.M)[1])
    vio = {k: int(re.search('<Numbers of '+k+r' Violated Endpoints>:\s*(\d+)', text)[1])
           for k in ('Setup', 'Hold')}
    res = {k: int(re.search(r'^\s*'+k+r'\s*\|\s*(\d+)/', rpt, re.M)[1])
           for k in ('Logic', 'Register', 'PLLA')}
    if (min(slack.values()) < 0 or any(vio.values()) or res['PLLA'] != 1 or res['Register'] < 300
            or 'GW5A-LV25MG121NC1/I0' not in rpt):
        raise RuntimeError(f'fixture timing or resource failure: {slack} {vio} {res}')
    return dict(clock_MHz=[50, 18, 100], active_constraints=len(got), slack_ns=slack,
                violated_endpoints=vio, resources_with_fixture=res)


def route(d, evidence, gw):
    run([str(gw), 'pwm_25k.tcl'], d/'syn', evidence/'build.log', 480)
    for name in ('pwm_25k.tr', 'pwm_25k.rpt.txt'):
        shutil.copyfile(d/'syn/impl/pnr'/name, evidence/name)
    for path in evidence.iterdir():
        path.write_bytes(path.read_bytes().replace(str(d).encode(), b'BUILD'))
    report = inspect_sta(evidence)
    print('ROUTED PLLA + PWM PASS', report, flush=True)
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    choice = parser.add_mutually_exclusive_group()
    choice.add_argument('--prim-sim', type=Path, help='Gowin IDE/simlib/gw5a/prim_sim.v instead of fault model')
    choice.add_argument('--gw-sh', type=Path, help='Gowin timing fixture only, no programming')
    args = parser.parse_args()
    name = 'timing' if args.gw_sh else ('vendor' if args.prim_sim else 'fault')
    dest = OUT/name
    dest.mkdir(parents=True, exist_ok=True)
    inputs = RTL + [RUNNER] + (SYN if args.gw_sh else [TB] + ([] if args.prim_sim else [MODEL]))
    start = hashes(ROOT, inputs)
    with tempfile.TemporaryDirectory(prefix='pwm25_') as tmp:
        d = Path(tmp)
        for f in inputs:
            (d/f).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT/f, d/f)
        evidence = d/'result'
        evidence.mkdir()
        print('Running '+name+' checks...', flush=True)
        if args.gw_sh:
            metrics = route(d, evidence, args.gw_sh.resolve(strict=True))
        else:
            lib = args.prim_sim.resolve(strict=True) if args.prim_sim else None
            metrics = simulate(d, evidence, lib)
        if hashes(ROOT, inputs) != start:
            raise RuntimeError('input changed during run')
        files = sorted(f.name for f in evidence.iterdir())
        report = dict(status='PASS', scope='Standalone clock and PWM only. No CPU, data CDC or board test.',
                      metrics=metrics, sha256=start, evidence_sha256=hashes(evidence, files))
        for f in files:
            shutil.copyfile(evidence/f, dest/f)
        (dest/'summary.json').write_text(json.dumps(report, indent=2)+'\n', encoding='utf-8')


if __name__ == '__main__':
    main()
