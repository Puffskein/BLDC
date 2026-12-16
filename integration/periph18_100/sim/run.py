#!/usr/bin/env python3
"""Icarus regression for the 18/100 MHz K103 peripheral. No board operations."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
CASES = [('tb_registers', 'PASS registers', [1700]),
         ('tb_peripheral','PASS peripheral', [0,1700,2777,2778,2779]),
         ('tb_reset','PASS reset', [0,1700,2777,2778,2779])]

def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def audit(work):
    netlist=(work/'tb_peripheral.vvp').read_text(encoding='utf-8',errors='replace')
    modules = re.findall(r'\.scope module, "([^"]+)" "(\w+)"',netlist)
    counts={'bldc_cdc_sync':11,'bldc_cdc_reset_sync':2,'bldc_cdc_mailbox':3,
            'bldc_core':1,'bldc_hall':1,'bldc_speed':1,'bldc_pwm_10khz':1,'bldc_irq':1}
    for name, count in counts.items():
        if sum(n==name for _,n in modules)!=count:
            raise RuntimeError('Wrong instance count for '+name)
    if ('u_irq_cdc','bldc_cdc_sync') not in modules:
        raise RuntimeError('No IRQ synchronizer')
    for side in ['s','m']:
        for suffix,top in [('cfg_data',102),('snap_data',81),('cmd_arg',31),('cmd_opcode',2)]:
            if not re.search(r'\.net "'+side+'_'+suffix+'", '+str(top)+r' 0,',netlist):
                raise RuntimeError('Bus width mismatch: '+side+'_'+suffix)
    sync=(work/'rtl/bldc_cdc_sync.sv').read_text(encoding='utf-8')
    if len(re.findall(r'<=\s*meta_q\s*;',sync))!=1 or 'assign sync_o = sync_q;' not in sync:
        raise RuntimeError('Check synchronizer topology')
    return counts

def main():
    p=argparse.ArgumentParser()
    p.add_argument('--out',type=Path,default=ROOT/'verification')
    p.add_argument('--soc',type=Path,help='Optionally test the actual E203 O13 fabric and PLIC from soc/e203')
    p.add_argument('--waves',action='store_true')
    a=p.parse_args()
    out=a.out.resolve()
    out.mkdir(parents=True,exist_ok=True)
    report=out/'summary.json'
    report.write_text('{"status":"RUNNING"}\n',encoding='utf-8')
    cases={}
    with TemporaryDirectory(prefix='bldc5_') as folder:
        work=Path(folder)
        for name in ('rtl','sim'):
            shutil.copytree(ROOT/name,work/name,ignore=shutil.ignore_patterns('__pycache__'))
        def run(cmd,tag,marker=None):
            r=subprocess.run(cmd,cwd=work,env=dict(os.environ,TMP='.',TEMP='.',TMPDIR='.',PYTHONUTF8='1'),
                             input=b'',stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=180)
            log=r.stdout.decode('utf-8','replace').replace(chr(13),'')
            log=log.replace(str(work.resolve()),'<work>').replace(str(work),'<work>')
            (out/(tag+'.log')).write_text(log,encoding='utf-8')
            if r.returncode or any(msg in log for msg in ('FATAL:', 'ERROR:', 'warning:', 'Traceback')):
                raise RuntimeError(f'{tag} exit={r.returncode}\n{log[-1500:]}')
            if marker:
                matches=[l for l in log.splitlines() if l.startswith(marker)]
                if len(matches)!=1:
                    raise RuntimeError('Missing unique completion marker: '+tag)
                print(matches[0],flush=True)
                cases[tag]=matches[0]
        for top,marker,offsets in CASES:
            run(['iverilog','-g2012','-Wall','-Isim','-s',top,'-o',top+'.vvp',
                 '-f','rtl/files.f','sim/'+top+'.sv'],top+'_compile')
            for offset in offsets:
                wave=a.waves and offset==1700 and top in ('tb_peripheral','tb_reset')
                run(['vvp',top+'.vvp',f'+OFFSET_PS={offset}']+(['+dump'] if wave else []),
                    top+'_'+str(offset), marker)
                if wave:
                    vcd=top[3:]+'.vcd'
                    shutil.copyfile(work/vcd,out/vcd)
        instances=audit(work)
        if a.soc:
            run([sys.executable,'-B','-X','utf8',str(ROOT/'tools/prepare_soc.py'),
                 '--soc',str(a.soc.resolve()),'--out',str(work/'fabric'),'--check'],
                'o13_plic','PASS O13+PLIC')
            sources=(work/'fabric/sources.f').read_text(encoding='utf-8').splitlines()
            (out/'soc_hashes.json').write_text(json.dumps(
                {src:digest(work/'fabric'/src) for src in sources},indent=2)+'\n',encoding='utf-8')
    sources=sorted(f for n in ('rtl','sim','tools','constraints') for f in (ROOT/n).iterdir()
                   if f.is_file() and f.suffix in ('.sv','.svh','.f','.py','.tcl'))
    result=dict(status='PASS',bus_half_ps=27778,motor_half_ps=5000,real_cpu=False,
                o13_plic=bool(a.soc),runs=cases,elaborated_instances=instances,
                sha256={f.relative_to(ROOT).as_posix():digest(f) for f in sources},
                evidence={n:digest(out/n) for n in [t+'.log' for t in cases]+
                          (['peripheral.vcd','reset.vcd'] if a.waves else [])+(['soc_hashes.json'] if a.soc else [])})
    report.write_text(json.dumps(result,indent=2)+'\n',encoding='utf-8')
    print('STAGE 5 PASS: peripheral cases=11, O13+PLIC='+('PASS' if a.soc else 'skipped'))
if __name__=='__main__':
    main()
