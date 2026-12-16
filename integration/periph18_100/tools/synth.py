#!/usr/bin/env python3
"""Synthesize the isolated slave for GW5A-25A. Does not perform PnR or programming."""
import argparse, hashlib, json, shutil, subprocess, tempfile
from pathlib import Path

ROOT=Path(__file__).resolve().parents[1]

def main():
    parser=argparse.ArgumentParser()
    parser.add_argument('--gw-sh',required=True)
    args=parser.parse_args()
    out=ROOT/'verification'/'synthesis'
    out.mkdir(parents=True,exist_ok=True)
    summary=out/'summary.json'
    summary.write_text('{"status":"RUNNING"}\n',encoding='utf-8')
    with tempfile.TemporaryDirectory(prefix='periph_') as d:
        work=Path(d)
        shutil.copytree(ROOT/'rtl',work/'rtl')
        items=(work/'rtl/files.f').read_text().splitlines()
        files=[x for x in items if x.endswith('.sv')]
        xml=['<?xml version="1.0" encoding="UTF-8"?>','<!DOCTYPE gowin-fpga-project>',
             '<Project><Template>FPGA</Template><Version>5</Version>',
             '<Device name="GW5A-25A" pn="GW5A-LV25MG121NC1/I0">gw5a25a-002</Device>','<FileList>']
        xml+=['<File path="'+s+'" type="file.verilog" enable="1"/>' for s in files]
        xml+=['<File path="clock.sdc" type="file.sdc" enable="1"/>','</FileList></Project>']
        (work/'periph.gprj').write_text('\n'.join(xml)+'\n',encoding='utf-8')
        (work/'clock.sdc').write_text('create_clock -name bus18 -period 55.556 [get_ports {clk_bus_i}]\n'
            'create_clock -name motor100 -period 10.000 [get_ports {clk_motor_i}]\n',encoding='utf-8')
        (work/'build.tcl').write_text('open_project periph.gprj\nset_option -top_module bldc_icb\n'
            'set_option -verilog_std sysv2017\nset_option -output_base_name periph\nrun syn\nexit\n')
        p=subprocess.run([args.gw_sh,'build.tcl'],cwd=work,input=b'',stdout=subprocess.PIPE,
                         stderr=subprocess.STDOUT,timeout=300)
        def clean(data):
            for path in (str(work),work.as_posix(),str(work.resolve()),work.resolve().as_posix()):
                data=data.replace(path.encode(),b'BUILD')
            return data
        log=clean(p.stdout)
        (out/'console.log').write_bytes(log)
        if p.returncode or b'ERROR ' in log or b'WARN ' in log:
            raise RuntimeError(log.decode(errors='replace')[-1200:])
        rpt=work/'impl/gwsynthesis/periph_syn.rpt.html'
        if not rpt.is_file():
            raise RuntimeError('No synthesis report. Files: '+str([x.name for x in (work/'impl').rglob('*')]))
        (out/'synthesis.html').write_bytes(clean(rpt.read_bytes()))
        for f in ('build.tcl','clock.sdc','periph.gprj'):
            shutil.copyfile(work/f,out/f)
        record=dict(status='PASS',scope='synthesis only, no physical CDC or STA',
            sha256={f:hashlib.sha256((work/f).read_bytes()).hexdigest() for f in files+['rtl/bldc_defs.svh']})
        summary.write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')
        print('PASS: standalone GW5A-25A synthesis')
if __name__=='__main__':
    main()
