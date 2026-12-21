"""19-pin characterization. Only saved reports leave temporary projects."""
import argparse, os, sys, subprocess, tempfile
from pathlib import Path
from build import ROOT, populate, archive

CASES = ('p1r1','p2r1','p3r1','p4r1','p1r2')
def tcl_bytes(case):
    if case not in CASES:
        raise ValueError(case)
    original = (ROOT/'gowin_prj/build_primer25k.tcl').read_bytes()
    for option, value in [('place',case[1]),('route',case[3])]:
        key = ('set_option -'+option+'_option ').encode()
        if original.count(key+b'1')!=1:
            raise ValueError('unexpected Tcl: '+option)
        original = original.replace(key+b'1',key+value.encode())
    return original

def destination(case):
    return ROOT/'verification/fpga_f'/('drive19' if case=='p1r1' else 'drive19_'+case)

def run(case,gw):
    dest=destination(case)
    with tempfile.TemporaryDirectory(prefix=case+'_',dir=os.getenv('BLDC_BUILD_ROOT')) as temp:
        stage=Path(temp)
        populate(stage,'drive19')
        script=stage/'gowin_prj/build_primer25k.tcl'
        script.write_bytes(tcl_bytes(case))
        env=dict(os.environ,BLDC_BUILD_ROOT=str(stage))
        result=subprocess.run([sys.executable,'-B','tools/build_fpga.py','--gw-sh',str(gw)],
            env=env,cwd=stage,input=b'')
        report=stage/'verification/fpga'
        if result.returncode:
            logfile=report/'console.log'
            if logfile.exists():
                print(logfile.read_text(encoding='utf8',errors='replace')[-3500:])
            result.check_returncode()
        xml=report/'impl/gwsynthesis/e203_bldc_soc_syn_rsc.xml'
        syn=ROOT/'verification/synthesis'
        syn.mkdir(exist_ok=True,parents=True)
        (syn/(case+'.xml')).write_bytes(xml.read_bytes())
        archive(report,dest,'drive19')
        (dest/'used.tcl').write_bytes(script.read_bytes())
        print(case,'only timing, resource, pin and settings evidence exported to',dest)
if __name__=='__main__':
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--gw-sh',type=Path,required=True)
    ap.add_argument('--case',choices=CASES)
    a=ap.parse_args()
    for case in ([a.case] if a.case else CASES):
        run(case,a.gw_sh.resolve(strict=True))
