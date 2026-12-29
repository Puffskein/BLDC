#!/usr/bin/env python3
"""Run the original SoC test with passive probes. Observed intervals are not STA."""
from pathlib import Path
import os, sys, json, tempfile, subprocess, shutil, re

root=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(root/'sim'))
import run_checks as checks

def main():
    src=checks.sources()
    out=root/'verification/timing/mailbox'
    out.mkdir(parents=True,exist_ok=True)
    record=out/'summary.json'
    record.write_text('{"status":"RUNNING"}\n',encoding='utf8')
    subprocess.run([sys.executable,'-B',str(root/'tools/prepare_primer25k.py'),'--check'],check=True)
    firmware=Path('firmware/base/build/ram.hex')
    with tempfile.TemporaryDirectory(prefix='probe_',dir=os.getenv('BLDC_BUILD_ROOT')) as d:
        work=Path(d)
        for sub in ('rtl','sim'):
            shutil.copytree(root/sub,work/sub,ignore=shutil.ignore_patterns('build','__pycache__'))
        (work/firmware).parent.mkdir(parents=True)
        shutil.copyfile(root/firmware,work/firmware)
        tb=root/'diagnostics/tb_mailbox.sv'
        shutil.copyfile(tb,work/'tb_mailbox.sv')
        (work/'sources.f').write_text('sim/timescale.v\n'+'\n'.join(src)+'\n',encoding='ascii')
        for tag,cwd,cmd in [
            ('compile',work,['iverilog','-g2012','-Irtl/core','-Irtl/bldc','-Isim','-s','tb_mailbox',
                             '-o','sim/probe.vvp','-f','sources.f','sim/primer25k/plla_test_model.v',
                             'sim/tb_soc_bldc.sv','tb_mailbox.sv']),
            ('mailbox',work/'sim',['vvp','-i','probe.vvp'])]:
            proc=subprocess.run(cmd,cwd=cwd,input=b'',env=dict(os.environ,TMP='.',TEMP='.',TMPDIR='.'),
                                capture_output=True,timeout=1200)
            log=(proc.stdout+proc.stderr).decode('utf8',errors='replace').replace('\r','')
            (out/(tag+'.log')).write_text(log,encoding='utf8')
            if proc.returncode or re.search('fatal:|error:|warning:',log,re.I):
                raise RuntimeError(log[-1300:])
    if log.count('PASS: E203 BLDC CPU UART=BLDC_OK')!=1:
        raise ValueError('No CPU marker')
    stats={}
    for i,name in enumerate(('cfg','cmd','snap')):
        rows=[tuple(map(int,m)) for m in re.findall(
            rf'MAILBOX id={i} n=(\d+) data_ps=(\d+) req_ps=(\d+) result_ps=(\d+) total_ps=(\d+)',log)]
        if not rows or [r[0] for r in rows]!=list(range(1,len(rows)+1)) or (
            f'DRAIN id={i} n={len(rows)} active=0' not in log):
            raise ValueError('Missing or incomplete transfer: '+name)
        if any(not (0<req<data<total and 0<res<total) for n,data,req,res,total in rows):
            raise ValueError('Incorrect order: '+name)
        stats[name]=dict(transactions=len(rows),min_publish_to_accept_ps=min(r[1] for r in rows),
                         min_request_to_accept_ps=min(r[2] for r in rows),
                         min_done_to_capture_ps=min(r[3] for r in rows))
        print(name,stats[name])
    hashes=checks.manifest()
    hashes.update({p.relative_to(root).as_posix():checks.sha(p) for p in (root/firmware,tb,Path(__file__).resolve())})
    record.write_text(json.dumps(dict(status='PASS',scope='single ideal-clock CPU run, not a physical delay bound',
        observations=stats,sha256=hashes,log_sha256=checks.sha(out/'mailbox.log')),indent=2)+'\n',encoding='utf8')
    print('PASS: all three CPU mailboxes completed with stable data')
if __name__=='__main__':
    main()
