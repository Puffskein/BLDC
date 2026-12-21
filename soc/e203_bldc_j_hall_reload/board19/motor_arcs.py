"""Summarize the data arcs of printed motor paths only, deduplicated by endpoint."""
from pathlib import Path
import csv,sys,json,re
from sweep import ROOT,CASES,destination
sys.path.insert(0,str(ROOT/'tools'))
from check_results import rows,read,sha,require

def trace(folder):
    report=read(folder/'review.json')
    p=folder/'impl/pnr/e203_bldc_soc_tr_content.html'
    require(sha(p)==report['hashes'][p.name],'report changed')
    rr=rows(p)
    selected=[q for q in csv.DictReader((folder/'paths.csv').read_text().splitlines()) if q['group']=='motor']
    arcs={}
    slack=None
    for i,z in enumerate(rr):
        if z.startswith('Slack '):
            slack=z.split()[1]
        if ' tC2Q ' not in z or '/u_bldc/' not in z:continue
        j=i+1
        while j<len(rr) and (' tNET ' in rr[j] or ' tINS ' in rr[j]):j+=1
        if j==i+1:continue
        key=(z.split()[-1],rr[j-1].split()[-1],float(slack))
        arcs[key]=rr[i:j]
    result=[]
    for q in selected:
        s=q['source'];d=q['destination'];t=float(q['slack_ns'])
        group='timer' if re.search('/u_pwm/(count_o|biased_q|count_down_o)',d) else 'other'
        source='reset' if '/u_motor_reset/' in s else 'hall' if '/u_hall/' in s else 'other'
        if group=='other' and source=='other' and t>=1:continue
        section=arcs.get((s,d,t))
        if not section:continue
        nets=[float(a.split()[1]) for a in section if ' tNET ' in a]
        cells=[a.split()[-1].split('u_bldc/')[-1] for a in section if ' tINS ' in a]
        result.append(dict(slack_ns=t,launch=source,endpoint=group,source=s.split('u_bldc/')[-1],
            destination=d.split('u_bldc/')[-1],fanout=int(section[0].split()[4]),
            first_net_ns=nets[0],total_net_ns=round(sum(nets),3),levels=len(cells),cells=' > '.join(cells)))
    wanted=sum(bool(re.search('/u_pwm/(count_o|biased_q|count_down_o)',q['destination']) or
             '/u_motor_reset/' in q['source'] or '/u_hall/' in q['source'] or float(q['slack_ns'])<1) for q in selected)
    require(wanted==len(result) and wanted>0,'incomplete arc extraction %d/%d' % (len(result),wanted))
    return result

def save(folder,out):
    hits=trace(folder)
    with out.open('w',newline='',encoding='utf-8-sig') as f:
        w=csv.DictWriter(f,fieldnames=list(hits[0]))
        w.writeheader()
        w.writerows(hits)
    print(folder.name,'matched',len(hits),'timer',sum(a['endpoint']=='timer' for a in hits),
          'reset to timer',sum(a['launch']=='reset' and a['endpoint']=='timer' for a in hits),flush=True)
if __name__=='__main__':
    for case in CASES:
        folder=destination(case)
        save(folder,folder/'motor_arcs.csv')
