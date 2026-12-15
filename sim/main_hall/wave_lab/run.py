"""ICB, PLIC and Hall waveform lab. Python 3.10+, iverilog + vvp; no board access."""
import argparse
import datetime
from hashlib import sha256
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory

HERE = Path(__file__).resolve().parent
ALL = ('config', 'cpu', 'events', 'hall')
TOPS = dict(config=['tb_cpu_config'], cpu=['tb_e203_hall','cpu_probe'],
            events=['tb_e203_events','events_probe'], hall=['tb_hall_lab'])
SOURCES = ('main.c','bldc_drv.h','bldc_drv.c','itcm.ld','boot.S','build_fw.py')


def digest(path):
    return sha256(path.read_bytes()).hexdigest()


def run(command, wd, log, tokens=()):
    # Relative temp paths and detached standard streams also work with
    # Icarus on Windows under Chinese directory names.
    result = subprocess.run(command,cwd=wd,input=b'',capture_output=True,timeout=600,
                            env=dict(os.environ,TEMP='.',TMP='.',TMPDIR='.',PYTHONUTF8='1'))
    text=(result.stdout+result.stderr).decode('utf-8','replace').replace('\r\n','\n')
    if text:
        log.write_text(text,encoding='utf-8')
    if result.returncode or 'FATAL:' in text or 'ERROR:' in text or any(t not in text for t in tokens):
        raise RuntimeError(f'Failed {log.name} (exit {result.returncode}), expected {tokens}\n{text[-1800:]}')
    return [s for s in text.splitlines() if s.startswith('PASS')]


def image_files(project,kind):
    return {name: HERE/'cpu_config.c' if name=='main.c' and kind=='config' else project/'firmware/main_hall'/name
            for name in SOURCES}


def prepare_firmware(project,out,kind,zig):
    image=out/'rom'/kind
    image.mkdir(parents=True)
    files=image_files(project,kind)
    source={name:digest(path) for name,path in files.items()}
    if zig:
        with TemporaryDirectory(dir=out) as td:
            staging=Path(td)
            for name,path in files.items():
                shutil.copyfile(path,staging/name)
            run([sys.executable,'-B','-X','utf8',staging/'build_fw.py','--zig',zig,
                 '--out',image],staging,image/'build.log',['PASS firmware'])
        manifest={'source':source,'image':digest(image/'ram.hex')}
        (image/'seal.json').write_text(json.dumps(manifest,indent=2)+'\n',encoding='utf-8')
    else:
        saved=project/'firmware/main_hall/rom'/kind
        manifest=json.loads((saved/'seal.json').read_text(encoding='utf-8'))
        if manifest['source']!=source or manifest['image']!=digest(saved/'ram.hex'):
            raise ValueError(f'{kind} firmware changed. Rebuild with --zig <Zig 0.13 executable>.')
        for name in ['ram.hex','seal.json']:
            shutil.copyfile(saved/name,image/name)
    if len((image/'ram.hex').read_bytes().splitlines())!=2048:
        raise ValueError('Invalid ITCM image size')
    return image/'ram.hex'


def testbench(project,work,out,case,rom,opts):
    # cwd for vvp is sim/ to satisfy the original ITCM $readmemh path.
    if case=='hall':
        files=['tb_hall_lab.sv','bldc_hall.sv','bldc_speed.sv']
        for name in files:
            shutil.copyfile((HERE if name.startswith('tb_') else project/'rtl')/name,work/name)
        flags=[f'+gap={opts.gap}',f'+filter={opts.filter}']
    else:
        srcs={'config':['tb_cpu_config.sv'],'cpu':['tb_e203_hall.sv','cpu_probe.sv'],
              'events':['tb_e203_hall.sv','tb_e203_events.sv','events_probe.sv']}[case]
        for name in srcs:
            shutil.copyfile((project/'sim/main_hall' if name.startswith('tb_e203_') else HERE)/name,work/name)
        files=['-I','rtl/core','-I','rtl/bldc','-f','sources.f','sim/primer25k/plla_test_model.v',*srcs]
        flags=[]
        target=work/'firmware/base/build/ram.hex'
        target.parent.mkdir(exist_ok=True,parents=True)
        shutil.copyfile(rom,target)
    roots=[x for name in TOPS[case] for x in ('-s',name)]
    run(['iverilog','-g2012',*roots,'-o',case+'.vvp',*files],work,out/(case+'_compile.log'))
    sim=work/'sim'
    sim.mkdir(exist_ok=True)
    success=run(['vvp','../'+case+'.vvp',*flags],sim,out/(case+'.log'),
                ['PASS: '+name for name in TOPS[case]])
    src=sim/(case+'.vcd')
    if not src.is_file() or src.stat().st_size==0:
        raise RuntimeError('Missing waveform '+str(src))
    shutil.copyfile(src,out/src.name)
    return success


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--case',choices=['all',*ALL],default='all')
    p.add_argument('--gap',type=int,default=100,help='Hall-only test interval in motor ticks (32..240)')
    p.add_argument('--filter',type=int,default=4,help='Hall-only stable samples (2..16)')
    p.add_argument('--zig',help='Rebuild ITCM from current sources using Zig 0.13')
    p.add_argument('--project',type=Path,default=HERE.parents[2],help='BLDC repository root')
    p.add_argument('--out',type=Path,help='New results directory (never overwrite an earlier run)')
    p.add_argument('--browse',action='store_true',help='Open the local waveform page after passing')
    opts=p.parse_args()
    if not 32<=opts.gap<=240 or not 2<=opts.filter<=16:
        p.error('--gap must be 32..240 and --filter must be 2..16')
    if opts.case not in ('all','hall') and (opts.gap,opts.filter)!=(100,4):
        p.error('--gap and --filter only apply to --case hall or all')
    if opts.zig and Path(opts.zig).is_file():
        opts.zig=str(Path(opts.zig).resolve())
    for cmd in ['iverilog','vvp']:
        if not shutil.which(cmd):
            p.error(cmd+' not on PATH. Install Icarus Verilog and add its bin folder.')
    project=opts.project.resolve()
    tools=project/'tools/main_hall'
    if not (project/'rtl/bldc_hall.sv').is_file():
        p.error('Expected rtl/bldc_hall.sv under the repository root. Check --project.')
    requested=ALL if opts.case=='all' else (opts.case,)
    stamp=datetime.datetime.now().strftime('%Y%m%d_%H%M%S_%f')
    out=opts.out.resolve() if opts.out else HERE/'runs'/stamp
    out.mkdir(parents=True,exist_ok=False)
    print(f'Output: {out}',flush=True)
    lines=[]
    with TemporaryDirectory(dir=out) as tmp:
        work=Path(tmp)/'soc'
        rom={}
        if requested!=('hall',):
            print('Preparing Primer 25K simulation copy. Full PLL model wait.',flush=True)
            run([sys.executable,'-B','-X','utf8',tools/'prepare_soc.py',
                 '--project',project,'--out',work],Path(tmp),out/'prepare.log')
            prep=out/'prepare.log'
            if prep.exists():
                prep.write_text(prep.read_text(encoding='utf-8').replace(str(work),'<temporary SoC copy>'),encoding='utf-8')
            for kind in sorted({'config' if k=='config' else 'main' for k in requested if k!='hall'}):
                rom[kind]=prepare_firmware(project,out,kind,opts.zig)
                lines.append(kind+' ITCM SHA256 '+digest(rom[kind]))
        else:
            work.mkdir()
        for name in requested:
            print('Simulating '+name+' ...',flush=True)
            success=testbench(project,work,out,name,rom.get('config' if name=='config' else 'main'),opts)
            lines.extend(success)
            print(*success,sep='\n',flush=True)
    from waves import make_views
    views=make_views(out,requested,opts.gap,opts.filter)
    lines.append(f'PASS: {len(views)} waveform presets. Cases: '+', '.join(requested))
    (out/'summary.txt').write_text('\n'.join(lines)+'\n',encoding='utf-8')
    print('ALL REQUESTED CHECKS PASS\n'+str(out/'index.html'),flush=True)
    if opts.browse:
        import webbrowser
        webbrowser.open((out/'index.html').as_uri())


if __name__=='__main__':
    try:
        main()
    except (RuntimeError,ValueError,OSError,subprocess.TimeoutExpired) as e:
        sys.exit('FAILED: '+str(e))
