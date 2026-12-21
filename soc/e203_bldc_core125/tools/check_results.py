#!/usr/bin/env python3
"""Validate a matching set of CPU tests and post-route reports, without editing RTL."""
from pathlib import Path
import argparse,hashlib,html,json,re,sys

ROOT=Path(__file__).resolve().parents[1]
def sha(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()
def require(ok,reason):
    if not ok: raise ValueError(reason)
def read(p):
    return json.loads(p.read_bytes())
def check_files(items,folder=ROOT):
    for f,d in items.items():
        require(sha(folder/f)==d,'File differs from the tested version: '+f)
def check_soc():
    out=ROOT/'verification/timing/soc'
    report=read(out/'summary.json')
    require(report['status']=='PASS' and report['real_cpu'] and report['rtl_files']==156,'Incomplete SoC results')
    check_files(report['sha256'])
    image=ROOT/'firmware/base/build'
    seal=read(image/'primer25k_firmware.json')
    check_files(seal['sources'])
    check_files(seal['artifacts'],image)
    require(sha(image/'ram.hex')==report['ram_sha256'],'Different firmware was tested')
    required={'tb_clock','tb_clint','tb_wakeup','tb_registers_1700','tb_bldc_o13','tb_soc_bldc'}
    required.update(f'tb_{suite}_{off}' for suite in ('peripheral','reset')
                    for off in (0,1700,2777,2778,2779))
    cases=set()
    for case in report['tests']:
        name=case['name']
        require(case['passed'] and sha(out/(name+'.log'))==case['sha256'],name+' failed or log changed')
        if not name.endswith('_compile'):cases.add(name)
    require(cases==required,'Incomplete coverage')
    directed=read(out.parent/'directed.json')
    require(directed['status']=='PASS' and directed['passed']==46,'Incomplete directed tests')
    log=out.parent/'directed.log'
    require(sha(log)==directed['log_sha256'],'Changed directed log')
    text=log.read_text(encoding='utf8')
    require(text.count('PASS Hall pipeline cycles=')==1,'Missing Hall comparison')
    for case in ('edge','frame'):
        for off in (0,1700,2777,2778,2779,1,9999):
            require(text.count(f'PASS Hall {case} offset_ps={off} ')==1,'Missing or repeated Hall test')
    for name,digest in directed['sha256'].items():
        f=ROOT/'sim'/name
        if not f.exists(): f=ROOT/'rtl/bldc'/name
        require(sha(f)==digest,'Changed directed test input: '+name)
    print('PASS: 46 directed and 16 SoC regression runs, including E203 firmware')
def rows(path):
    s=path.read_text(encoding='utf8',errors='replace')
    return [' '.join(html.unescape(re.sub('<[^>]*>',' ',line)).split())
            for line in re.findall(r'<tr\b.*?</tr>',s,flags=re.I|re.S)]
def timing():
    out=ROOT/'verification/timing/fpga'
    report=read(out/'summary.json')
    require(report['status']=='BUILT','No completed Gowin implementation')
    check_files(report['inputs'])
    name='e203_bldc_soc'
    p=out/'impl/pnr'
    files=[p/(name+suffix) for suffix in ('_tr_content.html','.rpt.txt','.pin.html')]
    r=rows(files[0])
    stat=files[1].read_text(encoding='utf8',errors='replace')
    pin=rows(files[2])
    def lookup(k):
        return int(next(x.split()[-1] for x in r if x.startswith('Numbers of '+k+' Violated Endpoints ')))
    counts={k:lookup(k) for k in ['Setup','Hold']}
    clocks={x.split()[1]:float(x.split()[3]) for x in r if re.match(r'\d+ \w+ (?:Base|Generated) ',x)}
    for clk,period in [('sys20',50.000),('motor100',10.),('clk50',20.),('rtc39k',25600.000)]:
        require(abs(clocks[clk]-period)<.005,'Unexpected clock period '+clk)
    physical={x.split()[0]:x.split()[2].split('/')[0] for x in pin if re.match(r'\w+ - [A-Z]+\d+/\d+ Y (?:in|out) ',x)}
    require(physical==dict(clk50='E2',reset_btn='H11',uart_rx='B3',uart_tx='C3'),'Unexpected board IO')
    resources={k:int(re.search(r'^\s*'+k+r'\s+\|\s+(\d+)/',stat,flags=re.M)[1])
               for k in ('Logic','Register','BSRAM','I/O Port')}
    require(resources['I/O Port']==4,'Unexpected board IO count')
    fmax={x.split()[1]:float(x.split()[3].split('(')[0]) for x in r if re.match(r'\d+ \w+ [\d.]+\(MHz\)',x)}
    perclk=[x for x in r if re.match(r'^(?:clk50|sys20|motor100|rtc39k) (Setup|Hold) ',x)]
    idx=[j for j,x in enumerate(r) if x.startswith('Path Number Path Slack From Node')]
    require(len(idx)>=4,'Missing timing path groups')
    # The four tables appear in this order in Gowin 1.9.11.03 Education.
    worst={}
    for tag,j in zip(('Setup','Hold','Recovery','Removal'),idx):
        parts=r[j+1].split()
        require(parts[0]=='1' and len(parts)>=8,'Unexpected path table '+tag)
        worst[tag]=dict(slack_ns=float(parts[1]),source=parts[2],destination=parts[3],
                        launch=parts[4],capture=parts[5],relation_ns=float(parts[6]))
    ok=(not any(counts.values()) and min(x['slack_ns'] for x in worst.values())>=0
        and fmax['sys20']>=20 and fmax['motor100']>=100)
    review=dict(status='PASS' if ok else 'FAIL',inputs_verified=True,physical_motor_pins=False,
       scope='Gowin post-route report only. No physical CDC sign-off or motor hardware.',
       violated_endpoints=counts,clock_ns=clocks,fmax_mhz=fmax,resources=resources,pins=physical,
       timing_by_clock=perclk,worst=worst,reports={f.name:sha(f) for f in files})
    (out/'timing_review.json').write_text(json.dumps(review,indent=2)+'\n',encoding='utf8')
    print('Timing:',review['status'],counts,'motor MHz',fmax['motor100'],'resources',resources)
    print('Review verification/timing/fpga/timing_review.json before any board use.')
    return ok
if __name__=='__main__':
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--timing',action='store_true',help='also verify post-route results and fail on violations')
    ap.add_argument('--timing-only',action='store_true')
    opt=ap.parse_args()
    if not opt.timing_only:check_soc()
    if opt.timing_only or opt.timing:
        if not timing():sys.exit(2)
