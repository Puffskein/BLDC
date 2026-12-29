"""Read-only J-DRIVE checks for Gowin V1.9.9.03 Education HTML reports.
Report timing and pin assignment only. Cannot certify pad delays, the board,
the freshness of the .fs, or which firmware is actually running.
"""
from collections import Counter
from hashlib import sha256
import re, html, csv, sys
from check_board import ROOT, BASE, check

PNR = ROOT/'board19/impl/pnr'

def require(ok, msg):
    if not ok:
        raise ValueError(msg)

def digest(b):
    return sha256(b).hexdigest()

def tables(fragment):
    for row in re.findall(r'<tr\b[^>]*>(.*?)</tr>',fragment,re.I|re.S):
        cols=re.findall(r'<td\b[^>]*>(.*?)</td>',row,re.I|re.S)
        if cols:
            yield [html.unescape(re.sub(r'<[^>]*>','',z)).strip() for z in cols]

def section(doc, name):
    start = doc.index('name="'+name+'"')
    return doc[start:doc.index('</table>',start)]

def check_timing():
    doc=(PNR/(BASE+'_tr_content.html')).read_text(encoding='utf8')
    sta=dict(tables(section(doc,'STA_Tool_Run_Summary')))
    for test in ['Setup','Hold']:
        require(sta['Numbers of '+test+' Violated Endpoints']=='0',test)
    tns=list(tables(section(doc,'Total_Negative_Slack_Report')))
    require(len(tns)==8 and all(float(x[2])==0 and int(x[3])==0 for x in tns),'TNS')
    freq = list(tables(section(doc,'Max_Frequency_Report')))
    expected_clocks={'clk50':50.0, 'sys20':20.0, 'motor100':100.0, 'rtc39k':0.039}
    require({x[1]:float(x[2].split('(')[0]) for x in freq}==expected_clocks,'clock constraints')
    require({(r[0],r[1]) for r in tns}=={(c,t) for c in expected_clocks for t in ('Setup','Hold')},'TNS clock coverage')
    for _,clk,f,m,*tail in freq:
        require(float(m.split('(')[0])>=float(f.split('(')[0]),clk)
        print(clk,'target',f,'Fmax',m)
    for sec in ['Setup_Slack_Table'+str(i) for i in range(1,6)]+['Hold_Slack_Table','Recovery_Slack_Table','Removal_Slack_Table','MIN_PULSE_WIDTH_TABLE']:
        paths=list(tables(section(doc,sec)))
        worst=min(paths,key=lambda p:float(p[1]))
        require(float(worst[1])>=0,sec+' negative slack '+worst[1])
        print(sec,len(paths),'listed, min slack',worst[1],'ns',*(worst[2:4] if sec!='MIN_PULSE_WIDTH_TABLE' else worst[-1:]))
    sdc=list(tables(section(doc,'SDC_Report')))
    expected=[s.strip() for s in (ROOT/'board19/primer25k.sdc').read_text(encoding='utf8').splitlines() if s.strip() and not s.strip().startswith('#')]
    require(Counter(c[2] for c in sdc)==Counter(expected),'SDC text')
    require(all(s[1]=='Actived' for s in sdc),'SDC inactive')
    print('SDC active',len(sdc),dict(Counter(c[0] for c in sdc)))
    for typ,kind in [('Setup','max'),('Hold','min')]:
        part=doc.split('name="'+typ+'_Analysis_Exceptions"')[1].split('name=')[0]
        constraints=part.split('Timing Path Constraint[')[1:]
        require(len(constraints)==sum(x.startswith('set_'+kind+'_delay ') for x in expected),typ+' delay groups')
        margins=[]
        drive_margins=[]
        for c in constraints:
            rows=list(tables(c))
            values=[float(line[1]) for line in rows if line[0]=='Slack']
            require('set_'+kind+'_delay' in c and values and min(values)>=0,typ+' exceptions')
            margins.append(min(values))
            if 'u_drive_sync/' in html.unescape(c.split('</h4>')[0]):
                for field,node in [('To','u_drive_sync/meta_q'),
                                   ('Launch Clk','motor100:[R]'), ('Latch Clk','sys20:[R]')]:
                    hits=[row[1] for row in rows if row[0]==field]
                    require(hits and all(node in x for x in hits),
                            typ+' drive readback CDC check '+field)
                drive_margins.append(min(values))
        require(len(drive_margins)==1,typ+' drive readback CDC group missing or duplicated')
        print(typ,'drive readback CDC min shown',drive_margins[0],'ns')
        print('set_'+kind+'_delay',len(margins),'groups with paths, min shown',min(margins),'ns')

def check_pins():
    cst=(ROOT/'board19/primer25k.cst').read_text(encoding='utf8')
    locs=re.findall(r'IO_LOC\s+"([^"]+)"\s+(\w+)',cst)
    attrs=dict(re.findall(r'IO_PORT\s+"([^"]+)"\s+([^;]+);',cst))
    report=(PNR/(BASE+'.pin.html')).read_text(encoding='utf8')
    headers,*pins=tables(section(report,'Pinout_by_Port_Name'))
    require(len(locs)==len(dict(locs))==len(set(k[1] for k in locs))==len(pins)==len(attrs)==19,'port count')
    require({row[0] for row in pins}==set(dict(locs))==set(attrs),'pin names')
    with (ROOT/'board19/wiring.csv').open(encoding='utf-8-sig',newline='') as fp:
        dock={r[16]:r[5] for r in list(csv.reader(fp))[1:] if r[16]}
    require(len(dock)==14 and all(dict(locs)[k]==v for k,v in dock.items()),'Dock')
    for fields in pins:
        row=dict(zip(headers,fields))
        name=row['Port Name']
        direction='out' if name.startswith(('hin_pad','lin_pad')) or name in ('uart_tx','adc_nsel_o','adc_sck_o') else 'in'
        spec=dict(re.findall(r'(\w+)=(\w+)',attrs[name]))
        require(row['Loc./Bank'].split('/')[0]==dict(locs)[name] and row['Constraint']=='Y' and row['Dir.']==direction,name)
        require(row['IO Type']==spec['IO_TYPE']=='LVCMOS33' and row['BankVccio']=='3.3',name+' IO')
        require(row['Drive']==spec.get('DRIVE','OFF') and row['Pull Mode']==spec['PULL_MODE'],name+' pull/drive')
        if name.startswith(('hin_pad','lin_pad')):
            require(row['Pull Mode']=='NONE',name+' no pulls')
        print('pin', name,row['Loc./Bank'],direction,row['IO Type'],row['Drive'],row['Pull Mode'])
    print('Pins verified: 19, Dock signals: 14. 6 gate outputs. Electrical levels not tested.')

if __name__ == '__main__':
    try:
        check()
        check_pins()
        check_timing()
        fs=PNR/(BASE+'.fs')
        require(fs.stat().st_size>0,'Empty bitstream')
        print('FS SHA256', digest(fs.read_bytes()))
        print('REPORT PASS: listed timing and pins only. Verify VERSION separately on the bare Dock.')
    except (OSError, ValueError, KeyError, IndexError, StopIteration) as exc:
        sys.exit(f'CHECK INCOMPLETE OR FAILED: {exc}. Review the original reports and tool version.')
