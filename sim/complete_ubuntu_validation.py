#!/usr/bin/env python3
"""Complete only a missing-Tk failure; reuse and verify successful RTL evidence."""
from pathlib import Path
import argparse
import hashlib
import json
import os
import platform
import shutil
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[1]
OUT=ROOT/'verification/ubuntu'


def main():
    parser=argparse.ArgumentParser()
    parser.add_argument('--tk-root',type=Path,required=True,help='Task-local extracted Ubuntu packages')
    args=parser.parse_args()
    previous=json.loads((OUT/'summary.json').read_text(encoding='utf-8'))
    result=dict(status='FAIL',scope='Ubuntu full RTL regression plus repaired optional Tcl check')
    try:
        if platform.system()!='Linux' or previous.get('os_release',{}).get('ID','').strip('"')!='ubuntu':
            raise RuntimeError('Requires Ubuntu receipt and native Linux execution')
        commands=previous.get('commands',[])
        if previous['status']!='FAIL' or len(commands)!=4 or any(c['exit_code'] for c in commands[:3]):
            raise RuntimeError('Only the final optional Tcl dependency failure can be resumed')
        if commands[3]['exit_code']==0 or 'Optional Tcl test requires tkinter' not in (OUT/'command_3.log').read_text():
            raise RuntimeError('Prior failure is not the supported missing-Tk condition')
        for name,expected in previous['sha256'].items():
            if hashlib.sha256((ROOT/name).read_bytes()).hexdigest()!=expected:
                raise RuntimeError('Successful-run source has changed: '+name)
        for name in ['timer/summary.json','timer/integration_summary.json','cdc/summary.json']:
            child=json.loads((ROOT/'verification'/name).read_text(encoding='utf-8'))
            if child['status']!='PASS': raise RuntimeError('Missing previous PASS: '+name)
            for source,expected in child['sha256'].items():
                if hashlib.sha256((ROOT/source).read_bytes()).hexdigest()!=expected:
                    raise RuntimeError('Child source hash mismatch: '+source)
        env=dict(os.environ)
        pybase=args.tk_root/'usr/lib'/f'python{sys.version_info.major}.{sys.version_info.minor}'
        env['PYTHONPATH']=str(pybase)+os.pathsep+str(pybase/'lib-dynload')
        env['LD_LIBRARY_PATH']=str(args.tk_root/'usr/lib')
        proc=subprocess.run([sys.executable,'sim/check_cdc_constraints.py'],cwd=ROOT,env=env,
                            stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=90)
        (OUT/'constraints_recheck.log').write_text(proc.stdout,encoding='utf-8')
        print(proc.stdout,end='')
        if proc.returncode or 'CONSTRAINT TEMPLATE PASS:' not in proc.stdout:
            raise RuntimeError('Optional Tcl recheck failed')
        shutil.copy2(OUT/'summary.json',OUT/'first_attempt.json')
        for directory in ('timer','cdc'):
            shutil.copytree(ROOT/'verification'/directory,OUT/directory,dirs_exist_ok=True)
        packages=[]
        for package in sorted(args.tk_root.parent.glob('*.deb')):
            metadata=subprocess.check_output(['dpkg-deb','-f',str(package),'Package','Version'],text=True)
            packages.append(dict(name=package.name,metadata=metadata,
                                 sha256=hashlib.sha256(package.read_bytes()).hexdigest()))
        result.update(status='PASS',original_run='first_attempt.json',
                      reused_successful_commands=commands[:3],
                      repaired_command=dict(command=[sys.executable,'sim/check_cdc_constraints.py'],exit_code=0),
                      dependency_method='Ubuntu repository packages extracted in task-local /tmp; no system install',
                      dependency_environment={k:env[k] for k in ('PYTHONPATH','LD_LIBRARY_PATH')},
                      dependency_packages=packages,os_release=previous['os_release'],tools=previous['tools'],
                      python=previous['python'],uname=previous['uname'],
                      sha256={**previous['sha256'],'sim/complete_ubuntu_validation.py':hashlib.sha256(Path(__file__).read_bytes()).hexdigest()},
                      evidence_sha256={p.relative_to(OUT).as_posix():hashlib.sha256(p.read_bytes()).hexdigest()
                                       for p in OUT.rglob('*') if p.is_file() and p.name!='completion.json'})
        print('UBUNTU VALIDATION COMPLETE: existing RTL PASS verified; Tcl recheck PASS')
    except Exception as exc:
        result['error']=str(exc)
        raise
    finally:
        (OUT/'completion.json').write_text(json.dumps(result,indent=2,ensure_ascii=False)+'\n',encoding='utf-8')


if __name__=='__main__':
    main()
