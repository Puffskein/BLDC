"""Build the same SoC with external Hall/pads. No programming files exported."""
import argparse, hashlib, json, os, shutil, subprocess, sys, tempfile
from pathlib import Path
ROOT = Path(__file__).resolve().parents[1]
B = ROOT/'board19'
def populate(dst, profile):
    for sub in ('rtl','gowin_prj','tools','firmware'):
        shutil.copytree(ROOT/sub,dst/sub,ignore=shutil.ignore_patterns('impl','__pycache__'))
    if profile == 'sys5':
        return
    top = (B/'e203_primer25k_pwm_top.v').read_text().replace('e203_primer25k_pwm_top','e203_primer25k_top')
    if profile == 'drive19':
        # Characterization ONLY in a disposable workspace to measure the output network.
        assert top.count('parameter integer MOTOR_OUTPUT_ENABLE = 0') == 1
        top = top.replace('parameter integer MOTOR_OUTPUT_ENABLE = 0','parameter integer MOTOR_OUTPUT_ENABLE = 1')
    (dst/'rtl/boards/primer25k/e203_primer25k_top.v').write_text(top)
    shutil.copyfile(B/'primer25k.cst',dst/'gowin_prj/primer25k.cst')
    shutil.copyfile(B/'primer25k.sdc',dst/'gowin_prj/primer25k.sdc')

def archive(src,dst,profile):
    # Keep only the current timing evidence. No bitstream or intermediate netlist.
    dst.mkdir(parents=True,exist_ok=True)
    data=json.loads((src/'summary.json').read_bytes())
    if data['status']!='BUILT': raise RuntimeError(str(src))
    data['scope']={'drive19':'timing characterization only, 19 IO, output logic present',
                   'board19':'external Hall, S2, ADC idle, 19 IO, bridges Hi-Z',
                   'sys5':'internal GPIO selftest, five IO'}[profile]
    (dst/'summary.json').write_text(json.dumps(data,indent=2)+'\n')
    shutil.copyfile(src/'console.log',dst/'console.log')
    p=dst/'impl/pnr'
    p.mkdir(parents=True,exist_ok=True)
    for suff in ['_tr_cata.html','_tr_content.html','.pin.html','.rpt.txt','.tr.html']:
        fn='e203_bldc_soc'+suff
        shutil.copyfile(src/'impl/pnr'/fn,p/fn)

def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--gw-sh',required=True)
    ap.add_argument('--profile',choices=['sys5','board19','drive19'],default='board19')
    a=ap.parse_args()
    with tempfile.TemporaryDirectory(prefix='path_',dir=os.getenv('BLDC_BUILD_ROOT')) as folder:
        stage=Path(folder)
        populate(stage,a.profile)
        # All programmer outputs stay inside the temporary tree.
        env=dict(os.environ,BLDC_BUILD_ROOT=str(stage))
        subprocess.run([sys.executable,'-B','tools/build_fpga.py','--gw-sh',a.gw_sh],env=env,cwd=stage,check=True)
        dest=ROOT/'verification'/'fpga_f'/a.profile
        archive(stage/'verification/fpga',dest,a.profile)
        print('Only reports exported to',dest)
if __name__=='__main__': main()

