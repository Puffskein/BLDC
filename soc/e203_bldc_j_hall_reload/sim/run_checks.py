#!/usr/bin/env python3
"""Run current project sources, without generating or patching any SoC RTL."""
from pathlib import Path
import argparse,hashlib,json,os,re,shutil,subprocess,sys,tempfile,time
import xml.etree.ElementTree as ET

ROOT=Path(__file__).resolve().parents[1]

def sha(f):
    return hashlib.sha256(f.read_bytes()).hexdigest()

def manifest():
    groups=['rtl','sim','firmware/base/src','gowin_prj','tools','constraints']
    return {p.relative_to(ROOT).as_posix():sha(p)
            for folder in groups for p in sorted((ROOT/folder).rglob('*'))
            if p.is_file() and not {'build','impl','__pycache__'}.intersection(p.relative_to(ROOT).parts)
            and not any(z.startswith('b6_') for z in p.relative_to(ROOT).parts) and p.suffix not in ('.user','.log','.vvp','.vcd','.pyc')}

def sources():
    prj=ROOT/'gowin_prj/e203_bldc_soc.gprj'
    tree=ET.parse(prj)
    assert tree.find('Device').get('pn')=='GW5A-LV25MG121NC1/I0'
    items=[(prj.parent/el.get('path')).resolve().relative_to(ROOT).as_posix()
           for el in tree.find('FileList') if el.get('enable')=='1']
    assert len(items)==len(set(items)) and all((ROOT/x).is_file() for x in items)
    src=[x for x in items if x.endswith(('.v','.sv'))]
    assert set(src)=={p.relative_to(ROOT).as_posix() for p in (ROOT/'rtl').rglob('*') if p.suffix in ('.sv','.v')}
    assert len(src)==157 and len([x for x in src if x.startswith('rtl/bldc/')])==12
    assert sum(x.endswith('/clk_unit.v') for x in src)==1
    cst=(ROOT/'gowin_prj/primer25k.cst').read_text(encoding='utf8')
    loc=re.findall(r'IO_LOC\s+"([^"]+)"\s+(\w+);',cst)
    assert len(loc)==5 and dict(loc)==dict(clk50='E2',reset_btn='H11',break_btn='H10',uart_rx='B3',uart_tx='C3')
    assert re.findall(r'(?m)^IO_PORT\s+"break_btn"\s+([^;]+);',cst)==['IO_TYPE=LVCMOS33 PULL_MODE=DOWN']
    assert len(re.findall(r'IO_PORT\s+"',cst))==5
    assert set(re.findall(r'IO_PORT\s+"([^"]+)"',cst))==set(dict(loc))
    return src

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--soc',action='store_true',help='also execute the checked CPU image')
    parser.add_argument('--cpu-only',action='store_true',help='only the full CPU test')
    args=parser.parse_args()
    soc=args.soc or args.cpu_only
    out=ROOT/'verification'/('cpu' if args.cpu_only else 'soc' if soc else 'rtl')
    out.mkdir(parents=True,exist_ok=True)
    summary=out/'summary.json'
    data={'status':'RUNNING','real_cpu':soc,'physical_motor_pins':False,'tests':[]}
    summary.write_text(json.dumps(data),encoding='utf8')
    try:
        src=sources()
        data['rtl_files']=len(src)
        data['sha256']=manifest()
        if soc:
            subprocess.run([sys.executable,'-B',str(ROOT/'tools/prepare_primer25k.py'),'--check'],check=True)
            data['ram_sha256']=sha(ROOT/'firmware/base/build/ram.hex')
        with tempfile.TemporaryDirectory(prefix='b6_',dir=os.environ.get('BLDC_BUILD_ROOT') or (str(ROOT) if str(ROOT).isascii() else None)) as folder:
            root=Path(folder).resolve()
            if any(x in root.parents for x in (ROOT/'rtl',ROOT/'sim')):
                raise ValueError('Use BLDC_BUILD_ROOT outside rtl/ and sim/')
            if os.name=='nt' and not str(root).isascii():
                raise RuntimeError('Set BLDC_BUILD_ROOT to an existing ASCII path')
            for sub in ['rtl','sim']:
                shutil.copytree(ROOT/sub,root/sub,ignore=shutil.ignore_patterns('__pycache__','b6_*','*.vvp','build','*.vcd'))
            if soc:
                fw=Path('firmware/base/build/ram.hex')
                (root/fw).parent.mkdir(parents=True)
                shutil.copyfile(ROOT/fw,root/fw)
            (root/'sim/build').mkdir()
            (root/'sim/build/sources.f').write_text('sim/timescale.v\n'+'\n'.join(src)+'\n',encoding='ascii')
            env=dict(os.environ,TMP='.',TEMP='.',TMPDIR='.')
            def run(tag,cmd,marker='',cwd=root):
                start=time.monotonic()
                path=out/(tag+'.log')
                p=subprocess.run(cmd,cwd=cwd,env=env,input=b'',capture_output=True,timeout=1200)
                log=(p.stdout+p.stderr).decode('utf-8',errors='replace').replace('\r','')
                path.write_text(log,encoding='utf8')
                ok=p.returncode==0 and (not marker or log.count(marker)==1) and not re.search(r'FATAL:|ERROR:|error:|warning:|WARNING:',log)
                data['tests'].append(dict(name=tag,passed=bool(ok),seconds=round(time.monotonic()-start,3),sha256=sha(path)))
                if not ok:
                    raise RuntimeError(f'{tag} exit={p.returncode}\n'+log[-1500:])
                print(next((x for x in log.splitlines() if marker and marker in x),'PASS: '+tag),flush=True)
            def compile_tb(top,files):
                run(top+'_compile',['iverilog','-g2012','-Irtl/core','-Irtl/bldc','-Isim','-s',top,
                    '-o','sim/build/'+top+'.vvp',*files])
            def simulate(top,marker,offset=None):
                opt=[] if offset is None else ['+OFFSET_PS='+str(offset)]
                capture = top=='tb_soc_bldc'
                if capture: opt.append('+irq_wave')
                run(top+('' if offset is None else '_'+str(offset)),['vvp','-i','build/'+top+'.vvp',*opt],marker,root/'sim')
                if capture:
                    wave=ROOT/'verification/timing/soc/cpu_irq.vcd'
                    wave.parent.mkdir(parents=True,exist_ok=True)
                    shutil.copyfile(root/'sim/cpu_irq.vcd',wave)
                    data['uart_vcd_sha256']=sha(wave)
            full=['-f','sim/build/sources.f']
            pll=['sim/primer25k/plla_test_model.v']
            if not args.cpu_only:
                board=['rtl/boards/primer25k/bldc_board_io.sv']
                compile_tb('tb_board_io',board+['sim/primer25k/tb_board_io.sv'])
                simulate('tb_board_io','PASS board IO')
                compile_tb('tb_s2_trip',board+[x for x in src if x.startswith('rtl/bldc/')]+['sim/primer25k/tb_s2_trip.sv'])
                simulate('tb_s2_trip','PASS S2 trip')
                compile_tb('tb_clock',pll+['rtl/boards/primer25k/clk_unit.v','sim/primer25k/tb_clock.sv'])
                simulate('tb_clock','PASS: primer25k clock control')
                for top,ls in [('tb_wakeup',['e203_exu_excp','sirv_gnrl_dffs']),
                               ('tb_clint',['e203_subsys_clint','sirv_clint_top','sirv_clint','sirv_gnrl_dffs','sirv_gnrl_bufs'])]:
                    compile_tb(top,['sim/wfi/'+top+'.sv']+['rtl/core/'+x+'.v' for x in ls])
                    simulate(top,'PASS')
                for top,marker in [('tb_registers','PASS registers'),('tb_peripheral','PASS peripheral'),('tb_reset','PASS reset')]:
                    compile_tb(top,[x for x in src if x.startswith('rtl/bldc/')]+['sim/'+top+'.sv'])
                    for offset in ([1700] if top=='tb_registers' else [0,1,1700,2777,2778,2779,9999]):
                        simulate(top,marker,offset)
                compile_tb('tb_bldc_o13',full+['sim/tb_bldc_o13.sv'])
                simulate('tb_bldc_o13','PASS O13+PLIC')
            compile_tb('tb_soc_bldc',full+pll+['sim/tb_soc_bldc.sv'])
            if soc:
                simulate('tb_soc_bldc','PASS: E203 BLDC CPU')
                run('tb_soc_s2',['vvp','-i','build/tb_soc_bldc.vvp','+S2'],'PASS: S2 SoC',root/'sim')
            data['status']='PASS'
    except Exception as e:
        data.update(status='FAIL',error=str(e))
        raise
    finally:
        summary.write_text(json.dumps(data,indent=2)+'\n',encoding='utf8')
    print('SOC PASS' if soc else 'RTL PASS')

if __name__=='__main__':
    main()
