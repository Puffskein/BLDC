"""Compile H and J side by side. Inject the monitor in a temporary testbench only."""
from pathlib import Path
import json, os, re, subprocess, tempfile, hashlib, shutil
root=Path(__file__).resolve().parents[1]
d=root/'diagnostics'
v=root/'verification/apply'
v.mkdir(parents=True,exist_ok=True)
status=v/'summary.json'
info=dict(status='RUNNING',tests=[],inputs={})
status.write_text(json.dumps(info))
def copy(p,name=None,ref=False):
    src=p.read_bytes()
    info['inputs'][p.relative_to(root).as_posix()]=hashlib.sha256(src).hexdigest()
    if ref:
        src=re.sub(rb'\b(bldc_core|bldc_pwm_10khz|bldc_pwm|bldc_hall)\b',rb'\1_ref',src)
    (w/(name or p.name)).write_bytes(src)
def run(cmd):
    p=subprocess.run(cmd,cwd=w,env=dict(os.environ,TMP='.',TEMP='.',TMPDIR='.'),
                     input=b'',capture_output=True,timeout=360)
    log=(p.stdout+p.stderr).decode(errors='replace').replace('\r','')
    if p.returncode or re.search(r'warning:|fatal:|error:',log,re.I):raise RuntimeError(log)
    return log
with tempfile.TemporaryDirectory(dir=os.getenv('BLDC_BUILD_ROOT')) as td:
    w=Path(td)
    for s in sorted((root/'rtl/bldc').glob('*.sv*')):copy(s)
    for s in sorted((d/'h_reference').glob('*.sv')):copy(s,'ref_'+s.name,True)
    copy(root/'sim/master.svh')
    copy(d/'apply_monitor.svh')
    with (w/'master.svh').open('a') as master:master.write('\n'+chr(96)+'include "apply_monitor.svh"\n')
    rtl=sorted(q.name for q in w.glob('*.sv'))
    for top,offs in [('tb_apply_banks',[0,1700,9999]),('tb_hall_frame',[0,1,9999]),
                     ('tb_break_frame_review',[0,1700]),('tb_peripheral',[1700]),
                     ('tb_cmd_format',[1]),('tb_reset',[1700]),('tb_rx_frame',[0])]:
        copy((d if top=='tb_apply_banks' else root/'sim')/(top+'.sv'))
        run(['iverilog','-g2012','-s',top,'-o','test.vvp',*rtl,top+'.sv'])
        for off in offs:
            for lead in range(3 if top=='tb_rx_frame' else 1):
                log=run(['vvp','-i','test.vvp',f'+OFFSET_PS={off}',f'+LEAD={lead}'])
                key=f'{top}_{off}_{lead}'
                path=v/(key+'.log')
                path.write_text(log)
                match=re.search(r'LOCKSTEP checked=(\d+) committed=(\d+) vetoed=(\d+)',log)
                if not match or not int(match[1]) or 'PASS' not in log:raise RuntimeError(log)
                print(key,match[0],flush=True)
                info['tests'].append([key,*map(int,match.groups()),hashlib.sha256(path.read_bytes()).hexdigest()])
info['totals']={k:sum(t[i+1] for t in info['tests']) for i,k in enumerate(['edges','applied','vetoed'])}
assert len(info['tests'])==14 and min(info['totals'].values())>0
info['status']='PASS'
status.write_text(json.dumps(info,indent=2)+'\n')
print('PASS H vs J',info['totals'])
