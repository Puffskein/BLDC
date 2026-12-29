"""Verify input hashes and both clock domains for each Gowin timing report."""
import sys, re, json, csv
from pathlib import Path
from build import ROOT, B
sys.path.insert(0,str(ROOT/'tools'))
from check_results import rows, read, check_soc, check_files, require, sha
V=ROOT/'verification'
MAPPING={'clk50':'E2','reset_btn':'H11','break_btn':'H10','uart_rx':'B3','uart_tx':'C3'}
PADS={'adc_nsel_o':'F5','adc_sck_o':'A11'}
for key,pins in [('hall_pad_i','H5 H8 G7'),('adc_din_i','L5 K11 E11'),('hin_pad','G10 G11 D10'),('lin_pad','D11 B10 B11')]:
    PADS.update({f'{key}[{i}]':p for i,p in enumerate(pins.split())})
def check_inputs(base,profile,case):
    import hashlib
    report=read(base/'summary.json')
    require(report['status']=='BUILT' and report['exit_code']==0,'Missing build '+str(base))
    hashes=report['inputs']
    topfile='rtl/boards/primer25k/e203_primer25k_top.v'
    prj='gowin_prj/e203_bldc_soc.gprj'
    board_files={topfile,'gowin_prj/primer25k.cst','gowin_prj/primer25k.sdc'}
    require(board_files.union({prj,'firmware/base/build/ram.hex'})<=set(hashes),'Missing inputs')
    for n,d in hashes.items():
        if n=='gowin_prj/build_primer25k.tcl':
            require((base/'used.tcl').read_bytes()==tcl_bytes(case),'Tcl strategy mismatch')
            require(sha(base/'used.tcl')==d,'Tcl hash mismatch')
            continue
        if profile!='sys5' and n in board_files:continue
        require(sha(ROOT/n)==d,'Source changed '+n)
    if profile!='sys5':
        top=(B/'e203_primer25k_pwm_top.v').read_text().replace('e203_primer25k_pwm_top','e203_primer25k_top')
        token='parameter integer MOTOR_OUTPUT_ENABLE = 0'
        require(top.count(token)==1 and (B/'e203_primer25k_top.v').read_text()==top,'GUI/default enable drift')
        if profile=='drive19':top=top.replace(token,token[:-1]+'1')
        require(hashes[topfile] in {hashlib.sha256(top.replace('\n',eol).encode()).hexdigest() for eol in ['\n','\r\n']},topfile)
        for fn in ['primer25k.sdc','primer25k.cst']:
            require(sha(B/fn)==hashes['gowin_prj/'+fn],fn)
        require((ROOT/prj).read_text().replace('../'+topfile,'e203_primer25k_top.v')==(B/Path(prj).name).read_text(),'GUI files')
    return hashes

def audit(base,profile,r):
    sdc=(ROOT/('gowin_prj' if profile=='sys5' else 'board19')/'primer25k.sdc').read_text().splitlines()
    bounds=25 if profile=='sys5' else 22
    narrow=[x for x in sdc if x.startswith(('set_false_path','set_clock_groups','set_multicycle_path'))]
    require(narrow==['set_false_path -from [get_ports {reset_btn uart_rx}]','set_false_path -to [get_ports {uart_tx}]'],'Unexpected timing exceptions')
    maxs=[x.split(' ',1)[1].rsplit(' ',1)[0] for x in sdc if x.startswith('set_max_delay ')]
    mins=[x.split(' ',1)[1].rsplit(' ',1)[0] for x in sdc if x.startswith('set_min_delay ')]
    require(len(set(maxs))==len(maxs)==bounds and maxs==mins,'CDC budget pairs')
    timing=[x for x in r if x.startswith('TC_')]
    (base/'constraints.txt').write_text('\n'.join(timing)+'\n')
    active={x.split(' ',2)[2] for x in timing if ' Actived ' in x}
    expected={ln for ln in sdc if ln.startswith(('create_','set_'))}
    pulse=min(float(x.split()[1]) for x in r if re.match(r'^\d+ [-.\d]+ [\d.]+ [\d.]+ (High|Low) Pulse Width ',x))
    warnings=[ln.strip() for ln in (base/'console.log').read_text(encoding='utf8',errors='replace').splitlines() if re.search(r'\((?:TA|PR|CT)\d+\)',ln)]
    return dict(pairs=bounds,missing=sorted(expected-active),inactive=[x for x in timing if ' Actived ' not in x],
                pulse_width_ns=pulse,pnr_warnings=warnings)

def bank_evidence(base, r):
    # A printed data-arc endpoint is evidence. A missing row is not.
    families=r'(?:compare/)?(?:ccr_[uvw]_q|rate_q|skip_q|arr_q|align_q|dead_q|sync_rect_q)'
    target=re.compile(r'/u_pwm/('+families+r')(?:_\d+)?_s\d+/CE$')
    pins={}
    for i,line in enumerate(r):
        if ' tNET ' not in line or not line.endswith('/CE'): continue
        match=target.search(line)
        if not match or ' tINS ' not in r[i-1]:continue
        arc=r[i-1].split()
        end=line.split()[-1]
        key=end.split('u_pwm/')[-1]
        node=arc[-1].split('u_bldc/')[-1]
        evidence=(match[1],node,int(arc[4]),float(line.split()[1]))
        if key in pins:
            require(pins[key][1:3]==evidence[1:3],'ambiguous CE driver '+key)
            if pins[key][-1] >= evidence[-1]: continue
        pins[key]=evidence
    with (base/'bank_pins.csv').open('w',newline='') as f:
        out=csv.writer(f)
        out.writerow(['endpoint','family','net_driver','fanout','max_reported_net_delay_ns'])
        for key,d in sorted(pins.items()):out.writerow([key,*d])
    drivers={}
    for family,node,fanout,delay in pins.values():
        item=drivers.setdefault(node,dict(fanout=fanout,loads_seen=0,groups=[],max_net_ns=0.0))
        item['loads_seen']+=1
        if family not in item['groups']:item['groups'].append(family)
        item['max_net_ns']=max(item['max_net_ns'],delay)
    # Fingerprint the observed registers and their physical locations. The
    # routing options may lead to the same placement or even identical timing.
    locs=sorted({(s.split()[-1],s.split()[-2]) for s in r if ' tC2Q ' in s})
    import hashlib
    return dict(drivers=drivers,observed_pins=len(pins),
        peak_fanout=max((d['fanout'] for d in drivers.values()),default=None),
        location_sample_sha256=hashlib.sha256(str(locs).encode()).hexdigest())

def reset_evidence(base,r):
    """Keep the physical fanouts explicitly printed for relevant sources."""
    result={}
    for i,line in enumerate(r):
        if ' tC2Q ' not in line or '/u_bldc/' not in line:continue
        a=line.split()
        pin=a[-1].split('u_bldc/')[-1]
        if not any(k in pin for k in ('u_motor_reset/', '/u_hall/', '/g_preload','/proposed','/retained')):continue
        key=result.setdefault(pin,dict(fanout=int(a[4]),location=a[5],arcs=0,longest_ns=0.0))
        require(key['fanout']==int(a[4]) and key['location']==a[5],'inconsistent launch pin')
        key['arcs']+=1
        if ' tNET ' in r[i+1]:
            key['longest_ns']=max(key['longest_ns'],float(r[i+1].split()[1]))
    return result

def reset_registers(case):
    import xml.etree.ElementTree as ET
    p=V/'synthesis'/(case+'.xml')
    root=ET.parse(p).getroot()
    block=root.find(".//*[@name='u_bldc']")
    cdc=block.find("*[@name='u_cdc']")
    m=cdc.find("*[@name='u_motor_reset']")
    core=block.find("*[@name='u_core']")
    require(m.get('Register')=='2' and cdc.get('Register','0')=='0','unexpected reset tree')
    return dict(sync_ff=int(m.get('Register')),hall_ff=core.find("*[@name='u_hall']").get('T_Register'),
        pwm_ff=core.find("*[@name='u_pwm']").get('T_Register'),sha256=sha(p))

def extract(base,profile):
    p=base/'impl/pnr'
    t,pins,rpt=[p/('e203_bldc_soc'+ext) for ext in ['_tr_content.html','.pin.html','.rpt.txt']]
    r=rows(t)
    require('Part Number GW5A-LV25MG121NC1/I0' in r and 'Tool Version V1.9.11.03 Education' in r,'Unexpected tool/part')
    physical={x.split()[0]:x.split() for x in rows(pins) if re.match(r'^\S+ - [A-Z]+\d+/\d+ Y (in|io|out) ',x)}
    mapping=MAPPING if profile=='sys5' else {**MAPPING,**PADS}
    if profile!='sys5':
        with (B/'wiring.csv').open(encoding='utf-8-sig',newline='') as s:
            wirelist=[row for row in list(csv.reader(s))[1:] if row[-2]]
        require(len(wirelist)==14 and {x[-2]:x[5] for x in wirelist}==PADS,'wiring vs package')
        require(len({tuple(x[1:4]) for x in wirelist})==14,'PMOD collision')
    require({k:x[2].split('/')[0] for k,x in physical.items()}==mapping,'Wrong pin mapping')
    for k,x in physical.items():
        gate=k.startswith(('hin_pad','lin_pad'))
        direction='io' if gate else 'out' if k in ('uart_tx','adc_nsel_o','adc_sck_o') else 'in'
        drive='OFF' if direction=='in' else '8' if k=='uart_tx' else '4'
        pull='UP' if k=='uart_rx' else 'DOWN' if direction=='in' and k!='clk50' else 'NONE'
        require(x[4]==direction and x[7:10]==['LVCMOS33',drive,pull] and x[16]=='3.3',k+' '+str(x))
    stat=rpt.read_text(encoding='utf8',errors='replace')
    res={k:int(re.search(r'^\s*'+k+r'\s+\|\s+(\d+)/',stat,re.M)[1]) for k in ('Logic','Register','BSRAM','I/O Port','PLLA')}
    require(res['I/O Port']==len(mapping),'IO count')
    clocks={x.split()[1]:float(x.split()[3]) for x in r if re.match(r'\d+ \w+ (?:Base|Generated) ',x)}
    require(clocks=={'clk50':20.0,'sys20':50.0,'motor100':10.0,'rtc39k':25600.0},'clocks')
    fmax={x.split()[1]:float(x.split()[3].split('(')[0]) for x in r if re.match(r'\d+ \w+ [\d.]+\(MHz\)',x)}
    counts={k:int(next(x.split()[-1] for x in r if x.startswith('Numbers of '+k+' Violated Endpoints '))) for k in ['Setup','Hold']}
    table=['setup','motor','cpu','motor_to_sys']+['sys_to_motor']+['hold','recovery','removal']
    idx=[j for j,x in enumerate(r) if x.startswith('Path Number Path Slack From Node')]
    require(len(idx)==len(table),'Table count')
    groups={}
    with (base/'paths.csv').open('w',newline='') as fh:
        w=csv.writer(fh)
        w.writerow('group index slack_ns source destination launch capture relation_ns skew_ns delay_ns'.split())
        for group,i in zip(table,idx):
            paths=[]
            for x in r[i+1:]:
                a=x.split()
                if len(a)!=9 or a[0]!=str(1+len(paths)):break
                paths.append(dict(ns=float(a[1]),source=a[2],destination=a[3],launch=a[4],capture=a[5]))
                w.writerow([group,*a])
            require(len(paths)>0,'Unexpected table '+group)
            groups[group]=paths
    for g,pair in [('motor','motor100 motor100'),('cpu','sys20 sys20'),('motor_to_sys','motor100 sys20'),('sys_to_motor','sys20 motor100')]:
        for a in groups.get(g,[]):
            require(' '.join(a[k].split(':')[0] for k in ('launch','capture'))==pair,g)
    # No inference from omitted paths. The report is capped by endpoints.
    match={}
    for name,src,dst in [('hall_to_cancel','/u_hall/','g_bridge'),('hall_to_counter','/u_hall/','u_pwm/(count_o|biased_q|count_down_o)'),
         ('hall_to_irq','/u_hall/','/u_irq/|/irq_motor'),('hall_all','/u_hall/',''),('deadtime_all','','g_bridge'),('counter_all','','u_pwm/(count_o|biased_q|count_down_o)')]:
        match[name]=next((x for x in groups['motor'] if re.search(src,x['source']) and re.search(dst,x['destination'])),None)
    worst={k:v[0] for k,v in groups.items()}
    constraints=audit(base,profile,r)
    passed=(constraints['pulse_width_ns']>=0 and not constraints['missing'] and not constraints['inactive'] and not any(counts.values()) and min(x['ns'] for x in worst.values())>=0 and fmax['motor100']>=100 and fmax['sys20']>=20)
    data=dict(constraints=constraints,status='PASS' if passed else 'FAIL',clocks=clocks,fmax=fmax,violated_endpoints=counts,pins=mapping,resources=res,
         worst=worst,within_reported_motor_paths=match,printed_motor_paths=len(groups['motor']),
         timing_models=[x for x in r if 'Delay Model' in x][:2],hashes={f.name:sha(f) for f in [t,pins,rpt]})
    data['bank_pins']=bank_evidence(base,r)
    data['reset_nets']=reset_evidence(base,r)
    data['under_0p5ns']=sum(x['ns']<0.5 for x in groups['motor'])
    data['under_1ns']=sum(x['ns']<1.0 for x in groups['motor'])
    data['meets_target']=passed and worst['setup']['ns']>=1.0
    (base/'review.json').write_text(json.dumps(data,indent=2)+'\n')
    return data

from sweep import CASES, destination, tcl_bytes
def main():
    results={}
    base_files={'rtl/bldc/bldc_'+n+'.sv' for n in ('hall','pwm_10khz')}
    for case in CASES:
        base=destination(case)
        files=check_inputs(base,'drive19',case)
        h=ROOT/'doc/h_baseline'/case
        baseline=read(h/'summary.json')['inputs']
        require((h/'used.tcl').read_bytes()==(base/'used.tcl').read_bytes(),'H vs J strategy mismatch')
        delta={n for n,h in baseline.items() if files.get(n)!=h}
        # This branch changes the ITCM image as well as the two J RTL files.
        # check_inputs already matches ram.hex to the current working tree.
        expected=base_files | {'firmware/base/build/ram.hex'}
        require(files['firmware/base/build/ram.hex']==read(ROOT/'firmware/base/build/primer25k_firmware.json')['artifacts']['ram.hex'],
                'UART firmware mismatch')
        require(set(files)==set(baseline) and delta==expected,'unexpected H input change '+str(delta^expected))
        d=extract(base,'drive19')
        d['reset_registers']=reset_registers(case)
        (base/'review.json').write_text(json.dumps(d,indent=2)+'\n')
        results[case]=d
        print(case,d['status'],'setup',d['worst']['setup']['ns'],'hold',d['worst']['hold']['ns'],
              'motor MHz',d['fmax']['motor100'],'CE peak',d['bank_pins']['peak_fanout'],
              'CE seen',d['bank_pins']['observed_pins'],'1ns target',d['meets_target'],flush=True)
    (V/'fpga_f/review.json').write_text(json.dumps(results,indent=2)+'\n')
    return 0 if all(d['status']=='PASS' for d in results.values()) else 2
if __name__=='__main__':sys.exit(main())
