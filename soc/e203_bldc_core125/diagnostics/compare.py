#!/usr/bin/env python3
"""Read archived STA samples, verify common constraints and CPU evidence."""
import sys,json,re
from pathlib import Path
from collections import Counter
root=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(root/'tools'))
from check_results import read, rows, require, sha, check_files, check_soc

def assess(sub):
    p=root/'verification'/sub
    review=read(p/'timing_review.json')
    build=read(p/'summary.json')
    require(build['status']=='BUILT' and build['exit_code']==0,'Missing FPGA run '+sub)
    rpt=p/'impl/pnr'
    check_files(review['reports'],rpt)
    lines=rows(rpt/'e203_bldc_soc_tr_content.html')
    sdc=[x.strip() for x in (root/'gowin_prj/primer25k.sdc').read_text(encoding='utf8').splitlines()
         if x.strip() and not x.lstrip().startswith('#')]
    actual=[r.split(' ',2)[2] for r in lines if r.startswith('TC_') and ' Actived ' in r]
    require(sorted(sdc)==sorted(actual) and len(actual)==6,'Changed or missing timing constraint')
    j=next(i for i,r in enumerate(lines) if r.startswith('Path Number Path Slack From Node'))
    paths=[]
    for row in lines[j+1:]:
        fields=row.split()
        if not fields or not fields[0].isdigit():break
        paths.append(dict(slack_ns=float(fields[1]),launch=fields[4],capture=fields[5],
                          src=fields[2].split('/u_bldc/')[-1],dst=fields[3].split('/u_bldc/')[-1],
                          relationship_ns=float(fields[6]),delay_ns=float(fields[8])))
    require(paths and paths[0]['slack_ns']==review['worst']['Setup']['slack_ns'],'Bad STA summary')
    return dict(status=review['status'],fmax=review['fmax_mhz'],resources=review['resources'],
                endpoints=review['violated_endpoints'],worst=review['worst'],
                clock_summary=review['timing_by_clock'],
                sample_clocks=dict(Counter(p['launch']+' -> '+p['capture'] for p in paths)),
                first_paths=paths)

def main():
    check_soc()
    v=root/'verification'
    old=read(v/'previous/summary.json')['inputs']
    new=read(v/'fpga/summary.json')['inputs']
    other=read(v/'default_options/summary.json')['inputs']
    check_files(new)
    diff={k for k in old.keys()|new.keys() if old.get(k)!=new.get(k)}
    expect={'rtl/bldc/bldc_'+p+'.sv' for p in ('core','deadtime','hall','pwm_10khz')}
    require(diff==expect,'Unexpected baseline FPGA delta')
    tcl='gowin_prj/build_primer25k.tcl'
    require({k for k in other.keys()|new.keys() if new.get(k)!=other.get(k)}=={tcl},'Default FPGA delta')
    alt=v/'default_options/build_primer25k.tcl'
    require(sha(alt)==other[tcl] and alt.read_bytes()==b''.join(x for x in
            (root/tcl).read_bytes().splitlines(keepends=True)
            if not x.startswith((b'set_option -place_option ',b'set_option -route_option '))),
            'Default options changed more than expected')
    sims=read(v/'soc/summary.json')
    prior=read(v/'previous/sim_summary.json')
    require(sims['ram_sha256']==prior['ram_sha256']==new['firmware/base/build/ram.hex'],'Firmware mismatch')
    logs=lambda data:{x['name']:x['sha256'] for x in data['tests']}
    require(logs(sims)==logs(prior),'CPU or component logs differ from baseline, review them')
    mailbox=read(v/'mailbox/summary.json')
    require(mailbox['status']=='PASS' and sha(v/'mailbox/mailbox.log')==mailbox['log_sha256'],'Mailbox check missing')
    check_files(mailbox['sha256'])
    result={'changed_rtl':sorted(diff),'identical_transcripts':len(logs(sims)),
            'scope':'Top setup paths are a sample. Evidence checks do not grant timing sign-off.',
            'runs':{tag:assess(tag) for tag in ('previous','fpga','default_options')}}
    for tag,m in result['runs'].items():
        print(tag,m['status'],m['fmax']['motor100'],m['endpoints'],m['sample_clocks'])
    (v/'comparison.json').write_text(json.dumps(result,indent=2)+'\n',encoding='utf8')
    print('Evidence and input comparison complete. Use tools/check_results.py --timing-only for sign-off status.')
if __name__=='__main__':
    main()
