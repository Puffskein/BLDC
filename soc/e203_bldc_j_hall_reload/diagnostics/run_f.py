"""Compare normal operation with E cycle by cycle, then check Break at COMMIT."""
import hashlib,json,os,re,shutil,subprocess,tempfile
from pathlib import Path
base=Path(__file__).resolve().parent
f=base.parent
out=f/'verification/compat'
out.mkdir(parents=True,exist_ok=True)
status=out/'summary.json'
record={'status':'RUNNING','inputs':{},'logs':{}}
status.write_text(json.dumps(record))
def source(p):
    data=p.read_bytes()
    record['inputs'][p.relative_to(f).as_posix()]=hashlib.sha256(data).hexdigest()
    return data.decode()
def test(name,top,files,expect,offset=0):
    def run(cmd):
        result=subprocess.run(cmd,input=b"",capture_output=True,cwd=w,timeout=360,env=dict(os.environ,TMP='.',TEMP='.',TMPDIR='.'))
        log=(result.stdout+result.stderr).decode(errors='replace').replace('\r','')
        if result.returncode or re.search('(?i)warning:|fatal:|error:',log):raise RuntimeError((cmd,result.returncode,log))
        return log
    run(['iverilog','-g2012','-s',top,'-o','test.vvp',*files])
    log=run(['vvp','-i','test.vvp',f'+OFFSET_PS={offset}'])
    print(log,flush=True)
    if log.count(expect)!=1:raise ValueError(name)
    dest=out/(name+'.log')
    dest.write_text(log)
    if name.startswith('illegal'):
        record.setdefault('hall_logs',{})[dest.name]=hashlib.sha256(dest.read_bytes()).hexdigest()
    else:
        record['logs'][dest.name]=hashlib.sha256(dest.read_bytes()).hexdigest()
with tempfile.TemporaryDirectory(dir=os.getenv('BLDC_BUILD_ROOT')) as folder:
    w=Path(folder)
    files=['compare_pwm.sv']
    (w/files[0]).write_text(source(base/files[0]))
    for tag,root in [('e',base/'e_pwm'),('t',f/'rtl/bldc')]:
        for i in ['bldc_pwm','bldc_deadtime','bldc_pwm_10khz']:
            text=source(root/(i+'.sv'))
            text=re.sub(r'\b(bldc_pwm_10khz|bldc_pwm|bldc_deadtime)\b',lambda m:m[1]+'_'+tag,text)
            files.append(i+'_'+tag+'.sv')
            (w/files[-1]).write_text(text)
    test('pwm','compare_pwm',files,'PASS: PWM E vs F ticks=300195 frames=30 cases=15')
    files=[]
    for p in [*sorted((f/'rtl/bldc').glob('*.sv*')),f/'sim/master.svh',f/'sim/tb_break_frame_review.sv']:
        (w/p.name).write_text(source(p))
        if p.suffix=='.sv':files.append(p.name)
    test('break','tb_break_frame_review',files,'PASS: Break frame review')
    tb=base/'tb_hall_qualify.sv'
    (w/tb.name).write_text(source(tb))
    report_name='illegal'
    for offset in (0,1,1700,4999,5000,5001,9999):
        test(report_name+str(offset),'tb_hall_qualify',files+[tb.name],'PASS: invalid Hall qualified trials=6',offset)
record['status']='PASS'
status.write_text(json.dumps(record,indent=2)+'\n')
