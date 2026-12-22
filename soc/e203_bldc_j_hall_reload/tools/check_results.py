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
def check_uart(log):
    text=log.read_text(encoding='utf8')
    expected=['BLDC_OK','OK RPM 1200','ERR RANGE','TARGET=1200 RUN=0 FAULT=1',
              'OK STOP','TARGET=0 RUN=0 FAULT=1','ERR CMD',
              'RPM 0..65535 | STATUS | STOP | HELP','OK STOP']
    require(re.findall(r'UART reply verified: ([^\r\n]+)',text)==expected,'UART response sequence '+str(log))
    require(re.search(r'UART RX bytes=52 claim3=([1-9][0-9]*) complete3=\1 STOP=2 SNAP=4',text),
            'UART accounting '+str(log))

def check_soc():
    out=ROOT/'verification/soc'
    report=read(out/'summary.json')
    require(report['status']=='PASS' and report['real_cpu'] and report['rtl_files']==157,'Incomplete SoC results')
    check_files(report['sha256'])
    image=ROOT/'firmware/base/build'
    seal=read(image/'primer25k_firmware.json')
    check_files(seal['sources'])
    check_files(seal['artifacts'],image)
    require(sha(image/'ram.hex')==report['ram_sha256'],'Different firmware was tested')
    required={'tb_board_io','tb_s2_trip','tb_soc_s2','tb_clock','tb_clint','tb_wakeup','tb_registers_1700','tb_bldc_o13','tb_soc_bldc'}
    required.update(f'tb_{suite}_{off}' for suite in ('peripheral','reset')
                    for off in (0,1,1700,2777,2778,2779,9999))
    cases=set()
    for case in report['tests']:
        name=case['name']
        require(case['passed'] and sha(out/(name+'.log'))==case['sha256'],name+' failed or log changed')
        if not name.endswith('_compile'):cases.add(name)
    require(cases==required,'Incomplete coverage')
    check_files(read(ROOT/'doc/lineage.json')['integrated'])
    check_uart(out/'tb_soc_bldc.log')
    print('PASS: CPU, S2, 23 SoC/RTL tests and source, log and firmware hashes')

def rows(path):
    s=path.read_text(encoding='utf8',errors='replace')
    return [' '.join(html.unescape(re.sub('<[^>]*>',' ',line)).split())
            for line in re.findall(r'<tr\b.*?</tr>',s,flags=re.I|re.S)]

def check_all():
    check_soc()
    v=ROOT/'verification'
    for name in ['external_pads','external_soc','limits','slot','compat','mailbox']:
        folder=(v/'timing'/name) if name=='mailbox' else v/name
        d=read(folder/'summary.json')
        require(d['status']=='PASS', name)
        if name=='mailbox':
            check_files(d['sha256'])
            require(sha(folder/'mailbox.log')==d['log_sha256'],name)
            require(len(d['observations'])==3, name)
        else:
            check_files(d['inputs'])
            if name in ['external_pads','external_soc']:
                runs={'pads0','pads1'} if name=='external_pads' else {'cpu0','cpu1','s2','invalid'}
                require(set(d['logs'])==runs|{'compile0','compile1'},name)
                if name=='external_soc': check_uart(folder/'cpu0.log')
                for k,digest in d['logs'].items():
                    require(sha(folder/(k+'.log'))==digest,k)
            if name=='compat':
                require(set(d['logs'])=={'pwm.log','break.log'},name)
                check_files(d['logs'],folder)
    for key,n in [('timing/directed.json',46),('boundary_f/result.json',20)]:
        d=read(v/key)
        require(d['status']=='PASS' and d['passed']==n,key)
        for fn,h in d['sha256'].items():
            hits=[ROOT/m/fn for m in ('rtl/bldc','sim','boundary') if (ROOT/m/fn).is_file()]
            require(len(hits)==1 and sha(hits[0])==h,fn)
        if 'log_sha256' in d:
            require(sha((v/key).with_suffix('.log'))==d['log_sha256'],key)
        else:
            require(sha(v/'boundary_f/cases.log')==d['cases_sha256'],key)
    print('PASS: pads + external Hall SoC, J UART, boundaries, mailbox, PWM and Break')

if __name__=='__main__':
    parser=argparse.ArgumentParser()
    group=parser.add_mutually_exclusive_group()
    group.add_argument('--soc-only',action='store_true')
    group.add_argument('--timing-only',action='store_true')
    arg=parser.parse_args()
    if arg.timing_only:
        import subprocess
        sys.exit(subprocess.call([sys.executable, '-B', str(ROOT/'board19/review.py')]))
    if arg.soc_only:check_soc()
    else:check_all()
