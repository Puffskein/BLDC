"""Validate the H/J lockstep logs and summarize five fully routed SoCs."""
import csv, json, re, sys, statistics
from pathlib import Path
from sweep import CASES,ROOT,destination
sys.path.insert(0,str(ROOT/'tools'))
from check_results import read, sha, require, check_files, rows

def checks():
    p=ROOT/'verification/apply'
    j=read(p/'summary.json')
    require(j['status']=='PASS' and len(j['tests'])==14,'H/J regression missing')
    check_files(j['inputs'])
    require(len(set(q[0] for q in j['tests']))==14,'duplicate cases')
    for name,count,success,veto,digest in j['tests']:
        log=p/(name+'.log')
        require(sha(log)==digest and f'LOCKSTEP checked={count} committed={success} vetoed={veto}' in log.read_text(),name)
    groups=read(ROOT/'verification/compat/summary.json')['hall_logs']
    require(len(groups)==7,'Hall coverage')
    check_files(groups,ROOT/'verification/compat')
    print('Validated sampled H vs J edges',j['totals'])

    h=read(ROOT/'doc/h_baseline/p1r1/summary.json')['inputs']
    for f in ('bldc_hall.sv','bldc_pwm_10khz.sv','bldc_pwm.sv','bldc_core.sv'):
        require(sha(ROOT/'diagnostics/h_reference'/f)==h['rtl/bldc/'+f],'H reference drift')
    for p in (ROOT/'rtl/bldc').glob('*.sv*'):
        if p.name not in ('bldc_hall.sv','bldc_pwm_10khz.sv'):
            require(sha(p)==h['rtl/bldc/'+p.name],'Changed shared RTL '+p.name)
    pad=ROOT/'verification/reset_board'
    d=read(pad/'summary.json')
    require(d['status']=='PASS' and set(d['logs'])=={'compile','lock','button'},'board reset missing')
    check_files(d['inputs'])
    for tag,digest in d['logs'].items():
        file=pad/(tag+'.log')
        require(sha(file)==digest,'modified board reset log')
        if tag!='compile':
            require('PASS BOARD RESET lock_loss='+str(int(tag=='lock')) in file.read_text(),'board reset result')
    print('PASS: active 19-pin SoC reset and loss-of-lock injection')
    focus=ROOT/'verification/hall_reload'
    d=read(focus/'summary.json')
    require(d['status']=='PASS' and set(d['tests'])=={'hall','direct','frozen'},'targeted coverage')
    check_files(d['inputs'])
    require(set(d['negative'])=={'early_hall','rearm_leak','stale_payload','bias_skew','stop_leak'},'negative controls')
    for k in ('tests','negative'):
        for name,digest in d[k].items():
            file=focus/(name+'.log')
            require(sha(file)==digest and (('FATAL:' if k=='negative' else 'PASS ') in file.read_text()),name)
    print('PASS: Hall flush, direct/frozen timer and five negative controls')

def critical(here,report):
    p=here/'impl/pnr/e203_bldc_soc_tr_content.html'
    require(sha(p)==report['hashes'][p.name],str(p))
    rr=rows(p)
    first=next(i for i,q in enumerate(rr) if q.startswith('Slack '))
    start=next(i for i in range(first,len(rr)) if ' tC2Q ' in rr[i])
    end=next(i for i in range(start,len(rr)) if rr[i].startswith('AT DELAY TYPE '))
    t=report['worst']['setup']
    section=rr[start:end]
    require(section[0].endswith(t['source']) and section[-1].endswith(t['destination']),'timing table drift')
    (here/'critical.txt').write_text('\n'.join(rr[first:end])+'\n')
    meta={k:round(sum(float(q.split()[1]) for q in section if ' '+k+' ' in q),3) for k in ('tNET','tINS','tC2Q')}
    meta['logic_levels']=sum(' tINS ' in q for q in section)
    meta['longest_net_ns']=max(float(q.split()[1]) for q in section if ' tNET ' in q)
    (here/'critical.json').write_text(json.dumps(meta,indent=2)+'\n')
    return meta

def main():
    checks()
    if '--functional' in sys.argv:return
    # Keep archived J timing results distinct from runs with a new ITCM image.
    image='firmware/base/build/ram.hex'
    for case in CASES:
        require(read(destination(case)/'summary.json')['inputs'][image]==sha(ROOT/image),
                'Firmware changed since the '+case+' run. Rerun sweep and review before comparing.')
    base=ROOT/'verification/fpga_f'
    report=read(base/'review.json')
    require(list(report)==list(CASES),'incomplete sweep')
    output=[]
    for label,case in [(label,c) for label in ('H','J') for c in CASES]:
        orig=label=='H'
        folder=ROOT/'doc/h_baseline'/case if orig else destination(case)
        j=read(folder/'review.json')
        if not orig:
            require(report[case]==j,'review changed')
            critical(folder,j)
        w=j['worst']
        u=j['bank_pins']
        t=w['setup']
        fit=read(folder/'summary.json')
        a=[r for r in csv.DictReader((folder/'paths.csv').read_text().splitlines()) if r['group']=='motor']
        require(len(a)==450,'expected 450 motor paths')
        pins={pin['endpoint'] for pin in csv.DictReader((folder/'bank_pins.csv').read_text().splitlines())}
        ce=[float(row['slack_ns']) for row in a if row['destination'].split('/u_pwm/')[-1] in pins]
        require(len(pins)==u['observed_pins'],'endpoint count changed')
        path_data=read(folder/'critical.json')
        launch=next(q for q in (folder/'critical.txt').read_text().splitlines() if ' tC2Q ' in q)
        under=[q for q in a if float(q['slack_ns'])<1]

        def reset_launch(q):
            return '/u_motor_reset/' in q['source']
        reset=[q for q in a if reset_launch(q)]
        roots={k:v['fanout'] for k,v in j.get('reset_nets',{}).items() if '/u_motor_reset/release_q' in k}
        def earliest(l):
            return min((float(q['slack_ns']) for q in l),default=None)
        hall=[q for q in a if '/u_hall/' in q['source']]
        timer=[q for q in a if re.search(r'/u_pwm/(?:count_o|biased_q|count_down_o)',q['destination'])]
        hall_timer=[q for q in timer if '/u_hall/' in q['source']]
        reset_timer=[q for q in timer if reset_launch(q)]
        output.append(dict(case=label+'_'+case,timed=j['status'],target_1ns='yes' if j['status']=='PASS' and t['ns']>=1 else 'no',
            setup_ns=t['ns'],motor_ns=w['motor']['ns'],cpu_ns=w['cpu']['ns'],hold_ns=w['hold']['ns'],
            recovery_ns=w['recovery']['ns'],removal_ns=w['removal']['ns'],
            cpu_motor_ns=w['sys_to_motor']['ns'],motor_cpu_ns=w['motor_to_sys']['ns'],
            setup_bad=j['violated_endpoints']['Setup'],hold_bad=j['violated_endpoints']['Hold'],
            fmax_motor_mhz=j['fmax']['motor100'],logic=j['resources']['Logic'],registers=j['resources']['Register'],
            bsram=j['resources']['BSRAM'],ce_peak=u['peak_fanout'],ce_seen=u['observed_pins'],
            ce_drivers=len(u['drivers']),ce_setup_min_ns=min(ce,default=None),ce_under1=sum(z<1 for z in ce),
            launch_fanout=int(launch.split()[4]),net_ns=path_data['tNET'],cell_ns=path_data['tINS'],
            levels=path_data['logic_levels'],pulse_ns=j['constraints']['pulse_width_ns'],
            under_1_reset=sum(reset_launch(q) for q in under),
            reset_worst_ns=min((float(q['slack_ns']) for q in reset),default=None),
            observed_root_fanout=int(launch.split()[4]) if orig else max(roots.values(),default=None),
            hall_ns=earliest(hall),reload_ns=earliest(timer),hall_timer_ns=earliest(hall_timer),reset_timer_ns=earliest(reset_timer),
            under_0p5=sum(float(i['slack_ns'])<.5 for i in a),
            under_1=sum(float(i['slack_ns'])<1 for i in a),
            critical_from=t['source'].split('/u_bldc/')[-1],critical_to=t['destination'].split('/u_bldc/')[-1],
            bitstream_sha256=fit['bitstream_sha256'],placement_sample=u['location_sample_sha256']))
    with (base/'comparison.csv').open('w',newline='',encoding='utf-8-sig') as stream:
        w=csv.DictWriter(stream,fieldnames=list(output[0]))
        w.writeheader(); w.writerows(output)
    sample=output[len(CASES):]
    keys=['setup_ns','hold_ns','recovery_ns','removal_ns','cpu_ns','cpu_motor_ns','motor_cpu_ns',
          'ce_setup_min_ns','reset_worst_ns','under_1_reset','under_1','observed_root_fanout','hall_ns','reload_ns','hall_timer_ns','reset_timer_ns',
          'fmax_motor_mhz','logic','registers','critical_from','critical_to']
    with (base/'paired.csv').open('w',newline='',encoding='utf-8-sig') as stream:
        f=csv.writer(stream)
        f.writerow(['case','setup_delta_ns']+[t+'_'+k for k in keys for t in ('H','J')])
        for h,i,case in zip(output,sample,CASES):
            f.writerow([case,round(i['setup_ns']-h['setup_ns'],3)]+[v[k] for k in keys for v in (h,i)])
    W=[d['setup_ns'] for d in sample]
    total=dict(cases=len(sample),timed=sum(t['timed']=='PASS' for t in sample),
        meet_1ns=sum(t['target_1ns']=='yes' for t in sample),min_ns=min(W),median_ns=statistics.median(W),
        max_ns=max(W),unique_placement_samples=len({z['placement_sample'] for z in sample}),
        unique_bitstreams=len({z['bitstream_sha256'] for z in sample}))
    (base/'stats.json').write_text(json.dumps(total,indent=2)+'\n')
    print(total)
if __name__=='__main__':main()
