"""Run the complete 19-pin SoC against a controllable PLL test clock."""
from pathlib import Path
import hashlib,sys,tempfile,shutil,subprocess,os,json,re
from concurrent.futures import ThreadPoolExecutor
D=Path(__file__).resolve().parent
ROOT=D.parent
sys.path.insert(0,str(ROOT/'sim'))
from run_checks import sources,sha
V=ROOT/'verification/reset_board'
V.mkdir(parents=True,exist_ok=True)
record=dict(status='RUNNING',inputs={},logs={})
target=V/'summary.json'
target.write_text(json.dumps(record))
def run(tag,cmd,marker=None):
    p=subprocess.run(cmd,cwd=w/'sim' if marker else w,input=b'',capture_output=True,timeout=1800,
        env=dict(os.environ,TMP='.',TEMP='.',TMPDIR='.'))
    text=(p.stdout+p.stderr).decode(errors='replace').replace('\r','')
    dest=V/(tag+'.log')
    dest.write_text(text)
    if p.returncode or re.search('warning:|fatal:|error:',text,re.I) or (marker and text.count(marker)!=1):
        raise RuntimeError(text[-620:])
    print(tag,'PASS',flush=True)
    return sha(dest)
with tempfile.TemporaryDirectory(dir=os.getenv('BLDC_BUILD_ROOT')) as work:
    w=Path(work)
    files=['sim/timescale.v']+[f for f in sources() if not f.endswith('/e203_primer25k_top.v')]
    files+=['board19/e203_primer25k_pwm_top.v','sim/primer25k/plla_test_model.v','diagnostics/tb_board_reset.sv']
    for sub in ('rtl','sim','board19','diagnostics'):
        shutil.copytree(ROOT/sub,w/sub,ignore=shutil.ignore_patterns('build','__pycache__','*.vvp','*.vcd','impl'))
    fw='firmware/base/build/ram.hex'
    (w/fw).parent.mkdir(parents=True)
    shutil.copyfile(ROOT/fw,w/fw)
    for p in files+[fw,'rtl/bldc/bldc_defs.svh','diagnostics/run_board_reset.py']:
        record['inputs'][p]=sha(w/p)
    (w/'files.f').write_text('\n'.join(files)+'\n')
    record['logs']['compile']=run('compile',['iverilog','-g2012','-Irtl/core','-Irtl/bldc','-Isim',
        '-s','tb_board_reset','-o','sim/test.vvp','-f','files.f'])
    with ThreadPoolExecutor(max_workers=2) as pool:
        tests={k:pool.submit(run,k,['vvp','-i','test.vvp']+(['+LOCK'] if n else []),
            'PASS BOARD RESET lock_loss='+str(n)) for n,k in enumerate(['button','lock'])}
        for key,j in tests.items():record['logs'][key]=j.result()
record['status']='PASS'
target.write_text(json.dumps(record,indent=2)+'\n')
