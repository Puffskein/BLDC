#!/usr/bin/env python3
"""Recheck the independent baseline, production and stress fixtures offline."""
from pathlib import Path
import hashlib
import json
import re
import subprocess
import sys
import run_core_timing as sta

root=sta.ROOT
compare=root/'reference'

def verify(folder,base,targets,required):
    for f in targets:
        d=folder/str(f)
        meta=json.loads((d/'summary.json').read_text(encoding='utf8'))
        if meta['sha256']!=sta.hashes(base,sta.SOURCES):
            raise RuntimeError(f'Stale sources {d}')
        if meta['evidence_sha256']!=sta.hashes(d,meta['evidence_sha256']):
            raise RuntimeError(f'Stale report {d}')
        result=sta.inspect(d,f)
        if any(meta[k]!=v for k,v in result.items()):
            raise ValueError(f'Report differs from summary {d}')
        if f in required and result['status']!='PASS':
            raise RuntimeError(f'Timing not met {d}')
        paths(d,f)

def paths(d,f):
    s=(d/'core.tr').read_text(encoding='utf-8').split('Note:Core Timing Report',1)[1]
    slack=[]
    for name in ('Setup','Hold','Recovery','Removal'):
        table=s.split(' '+name+' Paths Table\n',1)[1].split('\n\n',1)[0]
        rows=re.findall(r'^\s*\d+\s+(-?\d+\.\d+)\s+',table,re.M)
        minimum=min(map(float,rows))
        if name in ('Recovery','Removal') and minimum<0:
            raise RuntimeError(f'{name} violated: {d}')
        slack.append(minimum)
    print(d.relative_to(root).as_posix(),f,'MHz','setup/hold/recovery/removal ns',*slack,flush=True)

for src in sta.SOURCES:
    if src.startswith('syn/') and (root/src).read_bytes()!=(compare/src).read_bytes():
        raise RuntimeError('Timing fixture differs from reference: '+src)
verify(compare/'verification/core/timing',compare,[100,125],{100})
verify(sta.BUILD,root,[100,125,130,135],{100,125})
subprocess.run([sys.executable,'-B',str(root/'syn/run_budget.py')],check=True)
paths(root/'verification/budget',100)
print('PASS: 100, 125 MHz and 100 MHz + extra 2 ns setup budget. Baseline and 130/135 MHz exploratory results are reported separately.')
