#!/usr/bin/env python3
"""Run the delivered shell entry on actual Ubuntu and preserve environment proof."""
from pathlib import Path
import hashlib
import json
import platform
import shutil
import subprocess
import sys
import time

ROOT=Path(__file__).resolve().parents[1]
OUT=ROOT/'verification/ubuntu'


def main():
    OUT.mkdir(parents=True,exist_ok=True)
    summary=OUT/'summary.json'
    result=dict(status='RUNNING',platform=platform.platform(),python=sys.version)
    summary.write_text(json.dumps(result,indent=2)+'\n',encoding='utf-8')
    try:
        release=Path('/etc/os-release').read_text()
        osinfo=dict(line.split('=',1) for line in release.splitlines() if '=' in line)
        if platform.system()!='Linux' or osinfo.get('ID','').strip('"')!='ubuntu':
            raise RuntimeError('This receipt requires actual Ubuntu Linux')
        result['os_release']=osinfo
        result['uname']=list(platform.uname())
        result['tools']={}
        for tool,flag in [('iverilog','-V'),('vvp','-V'),('bash','--version')]:
            executable=shutil.which(tool)
            if not executable: raise RuntimeError('Missing dependency: '+tool)
            version=subprocess.run([executable,flag],capture_output=True,text=True,timeout=20)
            result['tools'][tool]=dict(path=executable,version=(version.stdout+version.stderr).splitlines()[0])
        sources=sorted([*ROOT.glob('rtl/*.sv'),*ROOT.glob('sim/*.py'),*ROOT.glob('sim/*.sv'),
                        ROOT/'sim/run_timer_checks.sh',ROOT/'doc/BLDC_timer逐拍规格.md'])
        result['sha256']={p.relative_to(ROOT).as_posix():hashlib.sha256(p.read_bytes()).hexdigest() for p in sources}
        start=time.monotonic()
        commands=[['bash','sim/run_timer_checks.sh'],[sys.executable,'sim/run_cdc_checks.py'],
                  [sys.executable,'sim/check_cdc_structure.py'],[sys.executable,'sim/check_cdc_constraints.py']]
        result['commands']=[]
        for index,command in enumerate(commands):
            log=OUT/f'command_{index}.log'
            with log.open('w',encoding='utf-8') as handle:
                proc=subprocess.run(command,cwd=ROOT,stdout=handle,stderr=subprocess.STDOUT,timeout=1800)
            result['commands'].append(dict(command=command,exit_code=proc.returncode,log=log.relative_to(ROOT).as_posix()))
            print(log.read_text(encoding='utf-8'),end='',flush=True)
            if proc.returncode: raise RuntimeError('Regression command failed: '+str(command))
        for path in ['verification/timer/summary.json','verification/timer/integration_summary.json','verification/cdc/summary.json']:
            child=json.loads((ROOT/path).read_text(encoding='utf-8'))
            if child['status']!='PASS': raise RuntimeError('Child result not PASS: '+path)
            for name,expected in child['sha256'].items():
                if hashlib.sha256((ROOT/name).read_bytes()).hexdigest()!=expected:
                    raise RuntimeError('Source changed during test: '+name)
        result.update(status='PASS',seconds=round(time.monotonic()-start,3))
        print('UBUNTU VALIDATION PASS',flush=True)
    except Exception as exc:
        result.update(status='FAIL',error=str(exc))
        raise
    finally:
        summary.write_text(json.dumps(result,indent=2,ensure_ascii=False)+'\n',encoding='utf-8')


if __name__=='__main__':
    main()
