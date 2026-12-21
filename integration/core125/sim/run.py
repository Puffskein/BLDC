#!/usr/bin/env python3
"""Portable Icarus regression. No writes to SoC, upstream branches or boards."""
from pathlib import Path
import argparse
import hashlib
import json
import os
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
RTL = sorted((ROOT/'rtl').glob('*.sv'))
CASES = [
    ('hall_speed', 'tb_hall_speed', [], 'PASS: tb_hall_speed'),
    ('core', 'tb_bldc_core', [], 'PASS core: DT_W=12 period_ns=10'),
    ('core_dt8', 'tb_bldc_core', ['-Ptb_bldc_core.DT_W=8'], 'PASS core: DT_W=8 period_ns=10'),
    ('joint', 'tb_joint', [], 'PASS joint:'),
]

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--case', choices=[c[0] for c in CASES], action='append')
    parser.add_argument('--out', type=Path, help='Result directory outside RTL')
    parser.add_argument('--waves', action='store_true', help='Save short joint test trace')
    opt = parser.parse_args()
    out = (opt.out or ROOT/'verification'/('partial' if opt.case else 'sim')).resolve()
    out.mkdir(parents=True, exist_ok=True)
    summary = out/'summary.json'
    summary.write_text('{"status":"RUNNING"}\n', encoding='utf-8')
    records = {}
    inputs = [*RTL, ROOT/'rtl/bldc_defs.svh', Path(__file__).resolve()]
    env = dict(os.environ,TEMP='.',TMP='.',TMPDIR='.')
    with tempfile.TemporaryDirectory(prefix='k103_') as d:
        for src in inputs:
            shutil.copyfile(src, Path(d)/src.name)
        for tag,top,params,marker in CASES:
            if opt.case and tag not in opt.case:
                continue
            src = ROOT/'sim'/(top+'.sv')
            inputs.append(src)
            shutil.copyfile(src, Path(d)/src.name)
            trace = opt.waves and tag=='joint'
            log = ''
            for command in (['iverilog','-g2012','-Wall','-s',top,*params,'-o',tag+'.vvp',
                             *[s.name for s in RTL],src.name],['vvp',tag+'.vvp']+(['+dump'] if trace else [])):
                proc = subprocess.run(command, cwd=d, env=env, input=b'', stdout=subprocess.PIPE,
                                      stderr=subprocess.STDOUT,timeout=180)
                log += proc.stdout.decode(errors='replace').replace('\r','')
                (out/(tag+'.log')).write_text(log,encoding='utf-8')
                if proc.returncode or any(s in log for s in ('FATAL:', 'ERROR:', 'warning:')):
                    raise RuntimeError(f'{tag}: {proc.returncode}\n{log[-1600:]}')
            match = [s for s in log.splitlines() if s.startswith(marker)]
            if len(match)!=1:
                raise RuntimeError(log[-800:])
            records[tag]=match[0]
            print(match[0],flush=True)
            if trace:
                shutil.copyfile(Path(d)/'joint.vcd',out/'joint.vcd')
    hashes = {p.relative_to(ROOT).as_posix():hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}
    report = dict(status='PASS',scope='motor only',cases=records,sha256=hashes)
    summary.write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8')
    print('PASS selected cases' if opt.case else 'ALL CORE100 CHECKS PASS')
if __name__=='__main__':
    main()
