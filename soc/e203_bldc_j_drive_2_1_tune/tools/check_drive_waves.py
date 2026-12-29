"""Audit board19 pin traces produced by tools/run_uart.py. No device access."""
from pathlib import Path
import argparse
from itertools import groupby

CW = {5:(2,1), 4:(4,1), 6:(4,2), 2:(1,2), 3:(1,4), 1:(2,4)}
ROOT = Path(__file__).resolve().parents[1]


def rows(path):
    fields, values = {}, {}
    t = None
    # This reader is specific to soc_wave._export (one scope, unsigned values).
    with path.open(encoding='ascii') as f:
        for s in map(str.strip, f):
            if s.startswith('$timescale') and s != '$timescale 1ns $end':
                raise ValueError('Expected ns time base')
            if s.startswith('$var '):
                fields[s.split()[3]] = s.split()[4]
            elif s.startswith('#'):
                if t is not None:
                    yield t, values.copy()
                t = int(s[1:])
            elif s and t is not None:
                v, k = s[1:].split() if s[0] == 'b' else (s[0], s[1:])
                values[fields[k]] = int(v, 2)
    if t is not None:
        yield t, values


def audit(folder, case):
    path = folder / ('soc_drive_' + case + '.vcd')
    prev, last, start = {}, -1, None
    on, off, first = [], [], []
    sectors, decisions, ccr = [], [], []
    first_edge = {}
    for t, r in rows(path):
        def check(ok, why):
            if not ok:
                raise ValueError(f'{path.name} at {t} ns: {why}')
        check(t > last, 'invalid timestamp')
        last = t
        h, l = r['hin_pad'], r['lin_pad']
        check(not (h & l), 'overlap')
        if h or l:
            check(all(r[k] for k in ('running','armed','pad_oe','phase_valid')), 'no permission')
            check(not any(r[k] for k in ('adc_trip','motor_watchdog','s2','reset','core_fault')), 'unsafe drive')
            hi, lo = CW[r['hall']]
            check(h in (0,hi) and l in (0,lo), 'wrong commutation')
            check(0 <= r['ccr_u'] <= 1500, 'CCR exceeds profile')
        if h and l:
            sectors.append(r['hall'])
        if r['pad_oe'] and not prev.get('pad_oe'):
            on.append(t)
        if not r['pad_oe'] and prev.get('pad_oe'):
            off.append(t)
        for name in ('s2','reset','motor_watchdog','adc_trip','pause_sys20'):
            if on and r[name]:
                first_edge.setdefault(name,t)
        if on and r['hall_pad']==7:
            first_edge.setdefault('hall',t)
        if r['running'] and r['pad_oe']:
            ccr.append(r['ccr_u'])
        if r['ack'] and not prev.get('ack') and r['pad_oe']:
            decisions.append((r['peak'],r['level'],r['ccr_u']))
        if h and not prev.get('hin_pad'):
            start=t
        if not h and prev.get('hin_pad') and len(first)<2:
            first.append((start,t-start))
        prev = r
    if len(on)!=1 or len(off)!=1 or not sectors or any(prev[k] for k in ('pad_oe','hin_pad','lin_pad')):
        raise ValueError(f'{case}: incomplete drive/stop or restart')
    extra=''
    if case=='stop':
        check([v for v,_ in groupby(sectors)] == [5,4,6,2,3,1,5], 'sector sequence')
        check(len(first)==2 and first[0][1]==600 and first[1][0]-first[0][0]==100000,'first pulses')
        extra=f'  first two high pulses (ns, width) {first}'
    if case=='trip':
        check(decisions==[(159,0,120),(160,1,130),(240,2,130),(0,0,100)],'interval response')
        check([v for v,_ in groupby(ccr)]==[120,130,100,110], 'duty response')
        check(prev['adc_trip'] and off[0]==first_edge['adc_trip'],'trip latch or cut')
        extra=f'  (peak,level,CCR) {decisions}'
    if case in ('stall','limit'):
        check(len(decisions)==(25 if case=='stall' else 10) and not prev['adc_trip'],'supervisory stop')
    if case=='limit':
        expected = [(471 if i==0 else 470, 2, max(120-30*i,0)) for i in range(10)]
        check(decisions==expected, 'sustained REDUCE at 471 and 470 counts')
        extra=f'  (peak,level,CCR) {decisions}'
    if case in ('s2','reset','hall','watchdog'):
        event='pause_sys20' if case=='watchdog' else case
        latency=off[0]-first_edge[event]
        check(0<=latency<=dict(s2=5,reset=5,hall=100,watchdog=39000)[case],'late cutoff')
        extra=f'  after {event} +{latency} ns'
    if case=='run':
        check(off[0]-on[0]>3100000000 and set(sectors)==set(CW),'missing long drive')
    print(f'PASS {case}: permit {on[0]}..{off[0]} ns{extra}')


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('folder',nargs='?',type=Path,default=ROOT/'verification')
    args=parser.parse_args()
    for case in ('stop','trip','s2','hall','reset','watchdog','stall','limit','run'):
        audit(args.folder,case)
