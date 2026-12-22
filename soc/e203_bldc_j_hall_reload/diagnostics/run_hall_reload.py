"""Targeted H/J equivalence, arithmetic oracles and checker sensitivity."""
import json,os,re,subprocess,hashlib,tempfile
from pathlib import Path
D=Path(__file__).resolve().parent
ROOT=D.parent
V=ROOT/'verification/hall_reload'
V.mkdir(exist_ok=True,parents=True)
target=V/'summary.json'
report=dict(status='RUNNING',inputs={},tests={},negative={})
def sha(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()
def run(args):
    result=subprocess.run(args,cwd=w,env=dict(os.environ,TEMP='.',TMP='.',TMPDIR='.'),
        capture_output=True,input=b'',timeout=320)
    return result.returncode,(result.stdout+result.stderr).decode(errors='replace').replace('\r','')
def test(tag,top,mode,inject=None):
    inputs=[D/(top+'.sv')]
    for name in (['bldc_hall'] if mode is None else ['bldc_pwm_10khz','bldc_pwm','bldc_deadtime']):
        inputs.append(ROOT/'rtl/bldc'/(name+'.sv'))
        if name!='bldc_deadtime':inputs.append(D/'h_reference'/(name+'.sv'))
    files=[]
    for p in inputs:
        data=p.read_bytes()
        report['inputs'][p.relative_to(ROOT).as_posix()]=sha(p)
        dest=p.name
        if p.parent.name=='h_reference':
            data=re.sub(rb'\b(bldc_pwm_10khz|bldc_pwm|bldc_hall)\b',rb'\1_ref',data)
            dest='ref_'+dest
        if inject and dest==inject[0]:
            assert data.count(inject[1])==1
            data=data.replace(inject[1],inject[2])
        files.append(dest)
        (w/dest).write_bytes(data)
    options=[] if mode is None else ['-P'+top+'.FROZEN='+str(mode)]
    rc,log=run(['iverilog','-g2012','-s',top,*options,'-o','test.vvp',*files])
    if rc or log.strip():raise RuntimeError(log)
    rc,log=run(['vvp','-i','test.vvp'])
    logfile=V/(tag+'.log')
    logfile.write_text(log)
    if inject:
        if not rc or ('FATAL: '+top+'.sv:') not in log or not re.search(inject[3],log):
            raise RuntimeError(tag+': '+log[-400:])
        report['negative'][tag]=sha(logfile)
        print('DETECTED',tag,flush=True)
    else:
        marker='PASS HALL_RESET' if mode is None else 'PASS RELOAD frozen='+str(mode)
        if rc or log.count(marker)!=1 or re.search(r'warning:|fatal:|error:',log,re.I):
            raise RuntimeError(tag+': '+log[-400:])
        report['tests'][tag]=sha(logfile)
        print(log.splitlines()[0],flush=True)
target.write_text(json.dumps(report))
report['inputs']['diagnostics/run_hall_reload.py']=sha(Path(__file__))
with tempfile.TemporaryDirectory(dir=os.getenv('BLDC_BUILD_ROOT')) as work:
    w=Path(work)
    ht='tb_hall_flush'
    pt='tb_reload_select'
    test('hall',ht,None)
    test('direct',pt,0)
    test('frozen',pt,1)
    test('early_hall',ht,None,('bldc_hall.sv',b'wire ready = filled_q[1]',b'wire ready = filled_q[0]','Hall behavior differs|early Hall'))
    test('rearm_leak',ht,None,('bldc_hall.sv',b'wire ready = filled_q[1] && !reconfigure;',b'wire ready = filled_q[1];','Hall behavior differs|early Hall'))
    test('stale_payload',pt,1,('bldc_pwm_10khz.sv',b'proposed_q <= {incoming_down',b'if (cfg_valid_i) proposed_q <= {incoming_down','H/J divergence|wrong origin'))
    test('bias_skew',pt,1,('bldc_pwm_10khz.sv',b'biased_q <= reload_select[1] ?',b"biased_q <= 1'b0 ?",'H/J divergence|wrong origin'))
    test('stop_leak',pt,1,('bldc_pwm_10khz.sv',b'{2{cfg_valid_i && write_window}}',b'{2{cfg_valid_i && (write_window || stop_i)}}','partial/early timer|H/J divergence'))
report['status']='PASS'
target.write_text(json.dumps(report,indent=2)+'\n')
