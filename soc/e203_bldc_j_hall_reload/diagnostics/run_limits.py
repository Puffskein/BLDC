from pathlib import Path
import hashlib,os,subprocess,json,tempfile,shutil
root=Path(__file__).resolve().parents[1]
sources=['rtl/bldc/bldc_'+i+'.sv' for i in ['pwm','pwm_10khz','deadtime']]+['diagnostics/tb_limits.sv']
out=root/'verification/limits'
out.mkdir(exist_ok=True,parents=True)
summary=out/'summary.json'
summary.write_text('{"status":"RUNNING"}')
with tempfile.TemporaryDirectory(dir=os.getenv('BLDC_BUILD_ROOT')) as d:
    for s in sources:shutil.copyfile(root/s,Path(d)/Path(s).name)
    log=''
    for argv in [['iverilog','-g2012','-Wall','-s','tb_limits','-o','t.vvp',*[Path(s).name for s in sources]],['vvp','t.vvp']]:
        r=subprocess.run(argv,input=b'',capture_output=True,env=dict(os.environ,TEMP='.',TMP='.',TMPDIR='.'),cwd=d,timeout=300)
        log+=(r.stdout+r.stderr).decode(errors='replace').replace('\r','')
        (out/'test.log').write_text(log)
        if r.returncode or 'warning:' in log:raise RuntimeError(log)
    if 'PASS LIMITS checks=83222 accepted=22509' not in log:raise RuntimeError(log)
    print(log.strip())
    sources.append('verification/limits/test.log')
    summary.write_text(json.dumps(dict(status='PASS',inputs={p:hashlib.sha256((root/p).read_bytes()).hexdigest() for p in sources}),indent=2)+'\n')

