"""External Hall and PWM pad tests, using the complete 20/100 MHz SoC and a separate Core fixture."""
from pathlib import Path
import argparse,sys,json,shutil,subprocess,os,tempfile,re
ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'sim'))
from run_checks import sources,sha
def main():
    ap=argparse.ArgumentParser()
    ap.add_argument('--vendor',type=Path,help='GW5A prim_sim.v (otherwise ideal PLL clock source)')
    ap.add_argument('--suite',choices=['soc','pads','all'],default='all')
    a=ap.parse_args()
    subprocess.run([sys.executable,'-B','tools/prepare_primer25k.py','--check'],cwd=ROOT,check=True)
    for suite in ('soc','pads') if a.suite=='all' else [a.suite]:
        out=ROOT/'verification'/('external_'+suite)
        out.mkdir(parents=True,exist_ok=True)
        record=out/'summary.json'
        vendor=a.vendor.resolve(strict=True) if suite=='soc' and a.vendor else None
        data=dict(status='RUNNING',logs={},model='GW5A' if vendor else 'fixture',
                  inputs={},model_sha=sha(vendor) if vendor else None)
        record.write_text(json.dumps(data))
        with tempfile.TemporaryDirectory(prefix='pad20_',dir=os.getenv('BLDC_BUILD_ROOT')) as d:
            w=Path(d)
            for sub in ('rtl','sim','board19'):
                shutil.copytree(ROOT/sub,w/sub,ignore=shutil.ignore_patterns('build','__pycache__','*.vvp','*.vcd','impl'))
            fw=Path('firmware/base/build/ram.hex')
            (w/fw).parent.mkdir(parents=True)
            shutil.copyfile(ROOT/fw,w/fw)
            def check(tag,args,marker=None):
                res=subprocess.run(args,cwd=w/'sim' if marker else w,input=b'',capture_output=True,timeout=1800,
                    env=dict(os.environ,TMP='.',TEMP='.',TMPDIR='.'))
                log=(res.stdout+res.stderr).decode('utf8',errors='replace').replace('\r','')
                filename=out/(tag+'.log')
                filename.write_text(log,encoding='utf8')
                errors=[x for x in log.splitlines() if re.search('error:|fatal:|warning:',x,re.I)
                        and not ('prim_sim.v:' in x and 'warning: @* found no sensitivities' in x)]
                if errors or res.returncode or (marker and log.count(marker)!=1):
                    raise RuntimeError(f'{tag} exit={res.returncode} errors={errors[:2]}\n'+log[:450])
                data['logs'][tag]=sha(filename)
                print(tag,next((l for l in log.splitlines() if marker and marker in l),'OK'),flush=True)
            if suite=='pads':
                top='tb_pwm_pads'
                files=(w/'board19/inputs.f').read_text().splitlines()
            else:
                top='tb_external'
                files=['sim/timescale.v']+[f for f in sources() if not f.endswith('/e203_primer25k_top.v')]
                files+=['board19/e203_primer25k_pwm_top.v']
                for name in ('board19/tb_external.sv','sim/uart_console.svh'):
                    data['inputs'][name]=sha(w/name)
                if not vendor: files+=['sim/primer25k/plla_test_model.v']
            for f in files+[str(fw),'rtl/bldc/bldc_defs.svh','board19/run.py']:
                data['inputs'][Path(f).as_posix()]=sha(w/f)
            (w/'test.f').write_text('\n'.join(files)+'\n')
            # Tests share read-only RTL and firmware. Each executable and log is distinct.
            jobs=[]
            for enable in [0,1]:
                opt=['-DCHECK_DRIVE'] if enable else []
                check('compile'+str(enable),['iverilog','-g2012','-Irtl/core','-Irtl/bldc','-Isim','-s',top,
                    *opt,'-o',f'sim/test{enable}.vvp','-f','test.f']+([vendor.as_posix()] if vendor else [])+(['board19/tb_external.sv'] if suite=='soc' else []))
                run=['vvp','-i',f'test{enable}.vvp']
                if suite=='pads':
                    jobs.append(('pads'+str(enable),run,'PASS PWM PADS enable='+str(enable)))
                else:
                    if enable:
                        jobs.append(('invalid',run+['+BAD'],'PASS external illegal Hall'))
                        jobs.append(('s2',run+['+S2'],'PASS: S2 SoC'))
                    jobs.append(('cpu'+str(enable),run,'PASS: E203 BLDC CPU'))
            from concurrent.futures import ThreadPoolExecutor
            with ThreadPoolExecutor(max_workers=int(os.getenv('BLDC_SIM_JOBS','1'))) as pool:
                futures=[pool.submit(check,*j) for j in jobs]
                for job in futures:
                    job.result()
        data['status']='PASS'
        record.write_text(json.dumps(data,indent=2)+'\n')
if __name__=='__main__':main()

