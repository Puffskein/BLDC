"""Run from F with python -B boundary/run.py . --out verification/boundary_f. Never edits the project."""
from pathlib import Path
import argparse, subprocess, tempfile, os, shutil, hashlib, json
here=Path(__file__).resolve().parent
ap=argparse.ArgumentParser(description=__doc__)
ap.add_argument('project',type=Path,help="project root containing rtl/ and sim/")
ap.add_argument('--out',type=Path,help='dedicated output directory (otherwise a unique one is created here)')
args=ap.parse_args()
root=args.project.resolve()
src=[*sorted((root/'rtl/bldc').glob('*.sv*')),root/'sim/master.svh',here/'tb_hall_boundary.sv']
if not (root/'rtl/bldc/bldc_icb.sv').is_file():ap.error("expected a full F project root")
if args.out:
 out=args.out.resolve()
 out.mkdir(parents=True,exist_ok=True)
else:out=Path(tempfile.mkdtemp(dir=here,prefix='run_'))
print('Outputs',out,flush=True)
summary=dict(status='RUNNING',passed=0,sha256={p.name:hashlib.sha256(p.read_bytes()).hexdigest() for p in src})
def save():
 (out/'result.json').write_text(json.dumps(summary,indent=2)+'\n',encoding='utf8')
save()
with tempfile.TemporaryDirectory(prefix='vcheck_') as td,(out/'cases.log').open('w',encoding='utf8') as log:
 work=Path(td)
 for f in src:shutil.copyfile(f,work/f.name)
 def run(cmd):
  p=subprocess.run(cmd,cwd=work,env=dict(os.environ,TMP='.',TEMP='.',TMPDIR='.'),input=b'',capture_output=True,timeout=120)
  s=(p.stdout+p.stderr).decode(errors='replace').replace('\r','')
  log.write(' '.join(cmd)+'\n'+s)
  if p.returncode or 'FATAL:' in s or 'warning:' in s:raise RuntimeError(s)
  return s
 run(['iverilog','-g2012','-s','tb_hall_boundary','-o','case.vvp',*[f.name for f in src if f.suffix=='.sv']])
 for off in [0,1700,2777,2778,2779]:
  for mode in ['+RESET_CASE','+DELTA=-1','+DELTA=0','+DELTA=1']:
   cmd=['vvp','-i','case.vvp',f'+OFFSET_PS={off}',mode]
   trace=off==0 and mode in ['+RESET_CASE','+DELTA=0']
   if trace:cmd.append('+trace')
   s=run(cmd)
   if s.count('PASS ')!=1:raise RuntimeError(s)
   if trace:
    name='reset_v.vcd' if mode=='+RESET_CASE' else 'hall_frame.vcd'
    shutil.copyfile(work/name,out/name)
   summary['passed']+=1
   print(next(x for x in s.splitlines() if x.startswith('PASS ')),flush=True)
summary['cases_sha256']=hashlib.sha256((out/'cases.log').read_bytes()).hexdigest()
summary['status']='PASS'
save()
