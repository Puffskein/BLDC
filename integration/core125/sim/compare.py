#!/usr/bin/env python3
"""Compare the merged SoC reference and candidate under the exact same stimulus."""
from pathlib import Path
import hashlib
import json
import os
import re
import subprocess
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT/'verification'/'comparison'
MODS = sorted(p.stem for p in (ROOT/'rtl').glob('*.sv'))
RENAME = re.compile(r'\b(' + '|'.join(MODS) + r')\b')
CASES = [
    ('tb_guard', 12, 4, 'PASS guard:'),
    ('tb_bldc_core', 12, 5, 'PASS core: DT_W=12 period_ns=10'),
    ('tb_bldc_core', 8, 5, 'PASS core: DT_W=8 period_ns=10'),
    ('tb_bldc_core', 12, 4, 'PASS core: DT_W=12 period_ns=8'),
    ('tb_joint', 12, 5, 'PASS joint:'),
]
def dual(s):
    # Clone just the DUT instance, driving the same inputs. Leave reference
    # outputs unconnected externally and read them by their actual port names.
    pat = r'\bbldc_core\s*#\(.*?\)\s*dut\s*\(.*?\);'
    inst, = re.findall(pat, s, re.S)
    outputs = re.findall(r'\.(\w+_o)\s*\(', inst)
    if len(outputs) != 13 or len(set(outputs)) != len(outputs):
        raise RuntimeError('Check port coverage: '+repr(outputs))
    ref = re.sub(r'\bdut\b','gold',inst.replace('bldc_core','ref_bldc_core'))
    ref = re.sub(r'(\.\w+_o)\s*\(\w+\)', r'\1()', ref)
    probes = outputs + ['hall_update','code_valid','seq','hall','phase_valid_q','phase_q',
                         'running','fault_q','pending_q','period_evt','u_pwm.count_o',
                         'u_pwm.count_step_o','u_pwm.pwm_raw_o','u_pwm.count_down_o']
    logic = ['integer checked_edges=0;', 'always @(posedge clk) begin', '    #0.1;',
             '    checked_edges=checked_edges+1;']
    for x in probes:
        logic.append('    if(dut.'+x+' !== gold.'+x+') $fatal(1,"Mismatch '+x+' edge=%0d",checked_edges);')
    logic.extend(['end', 'final $display("LOCKSTEP edges=%0d",checked_edges);'])
    # Apply the two deliberate synchronization-skew injections to both DUTs.
    s = re.sub(r'((?:force|release) dut\.[^;]+;)', lambda m:m[0]+' '+m[0].replace('dut.','gold.'), s)
    return s.replace(inst,inst+'\n'+ref+'\n'+'\n'.join(logic)+'\n')

def main():
    OUT.mkdir(parents=True, exist_ok=True)
    summary = OUT/'summary.json'
    summary.write_text('{"status":"RUNNING"}\n',encoding='utf-8')
    paths = [Path(__file__).resolve()]
    report = {}
    env = dict(os.environ,TEMP='.',TMP='.',TMPDIR='.')
    with TemporaryDirectory(prefix='dual_') as d:
        tmp = Path(d)
        for sub,prefix in [('rtl',''),('reference/rtl','ref_')]:
            for path in sorted((ROOT/sub).glob('*.sv*')):
                paths.append(path)
                text = path.read_text(encoding='utf-8')
                if prefix:
                    text = RENAME.sub(lambda m:prefix+m[0],text).replace('"bldc_defs.svh"','"ref_bldc_defs.svh"')
                (tmp/(prefix+path.name)).write_text(text,encoding='utf-8')
        sources = sorted(p.name for p in tmp.glob('*.sv'))
        for top,dt,half,marker in CASES:
            tag=f'{top}_dt{dt}_{500//half}mhz'
            path=ROOT/'sim'/(top+'.sv')
            paths.append(path)
            (tmp/path.name).write_text((path.read_text(encoding='utf-8') if top == 'tb_guard' else dual(path.read_text(encoding='utf-8'))),encoding='utf-8')
            opts = [] if top!='tb_bldc_core' else [f'-P{top}.DT_W={dt}',f'-P{top}.HALF_NS={half}']
            log=''
            for cmd in (['iverilog','-g2012','-Wall','-s',top,*opts,'-o','dual.vvp',*sources,path.name],
                        ['vvp','dual.vvp']):
                r=subprocess.run(cmd,cwd=tmp,input=b'',stdout=subprocess.PIPE,
                                 stderr=subprocess.STDOUT,env=env,timeout=300)
                log+=r.stdout.decode(errors='replace').replace('\r','')
                (OUT/(tag+'.log')).write_text(log,encoding='utf-8')
                if r.returncode or any(x in log for x in ['warning:', 'ERROR:', 'FATAL:']):
                    raise RuntimeError(tag+'\n'+log[-1500:])
            cnt, = re.findall(r'^LOCKSTEP edges=(\d+)',log,re.M)
            if marker not in log or int(cnt)<40000:
                raise ValueError(tag+' incomplete')
            report[tag]=int(cnt)
            print('PASS',tag,'edges='+cnt,flush=True)
    hashes = {p.relative_to(ROOT).as_posix():hashlib.sha256(p.read_bytes()).hexdigest() for p in paths}
    summary.write_text(json.dumps(dict(status='PASS',output_ports=13,edges=report,sha256=hashes),
                                  indent=2)+'\n',encoding='utf-8')
if __name__=='__main__':
    main()
