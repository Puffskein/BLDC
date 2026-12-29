"""Resolve passive probes from the actual RV32 build and format Verilator samples for GTKWave."""
from itertools import groupby
import struct


def shadow_word(elf):
    """ELF32 little endian. struct motor has 15 32-bit fields, including enums."""
    data = elf.read_bytes()
    if data[:6] != b"\x7fELF\x01\x01":
        raise ValueError("Expected little-endian ELF32")
    off, = struct.unpack_from("<I", data, 32)
    stride, count = struct.unpack_from("<HH", data, 46)
    sections = [struct.unpack_from("<10I", data, off+i*stride) for i in range(count)]
    results = []
    for sh in sections:
        if sh[1] != 2:  # SHT_SYMTAB
            continue
        strings = sections[sh[6]][4]
        for pos in range(sh[4], sh[4]+sh[5], sh[9]):
            name, addr, size = struct.unpack_from("<III", data, pos)
            if data.startswith(b"shadow\0", strings+name):
                results.append((addr-0x90000000, size))
    (offset, size), = results
    if size != 60 or offset % 4 or not (0 <= offset <= 16384-size):
        raise ValueError("Review shadow layout and firmware/base/src/motor_control.h")
    return offset // 4


def write_trace(src, out, negative):
    rows = [list(map(int, line.split())) for line in src.read_text().splitlines()]
    # Raw simulator samples contain the *actual* shadow object in DTCM.
    # A repeated demand on HOLD has no edge. limited_ticks identifies this step.
    def changes(i):
        return [v for v,_ in groupby(row[i] for row in rows)]
    if not rows or any(len(r)!=12 or any(r[6:]) for r in rows):
        raise ValueError("Missing SoC probe or nonzero motor output")
    final = 0xb16f207e if negative else 0xb16f247a
    if rows[-1][1]!=final or not rows[0][1]&1:
        raise ValueError("Wrong BIST result")
    if negative:
        if any(any(r[2:6]) for r in rows):
            raise ValueError("Controller ran on failed synthetic data")
    else:
        if (changes(4)!=[0,120,130,100,110,0] or changes(5)!=[0,1,2,0] or
                rows[-1][2:4]!=[5,12]):
            raise ValueError(f"Unexpected shadow CCR/limited_ticks/fault {rows}")
    fields = [('test_stat',32), ('replay_state',32), ('replay_fault',32),
              ('sim_ccr',32), ('limited_ticks',32), ('ccr_u',17), ('ccr_v',17),
              ('ccr_w',17), ('running',1), ('hin_pad',3), ('lin_pad',3),
              ('test_busy',1), ('test_done',1), ('test_trip',1)]
    preset = ['[dumpfile] "soc_selftest.vcd"']
    start = rows[0][0]
    with (out/'soc_selftest.vcd').open('w', encoding='ascii', newline='\n') as f:
        f.write(f'$comment Verilator, first SELFTEST, t=0 at {start} ns $end\n')
        f.write('$timescale 1ns $end\n$scope module soc $end\n')
        for i,(name,width) in enumerate(fields):
            suffix = f' [{width-1}:0]' if width>1 else ''
            f.write(f'$var wire {width} {chr(65+i)} {name}{suffix} $end\n')
        f.write('$upscope $end\n$enddefinitions $end\n')
        old = [None]*len(fields)
        for t, *values in rows:
            values.extend((values[0]>>b)&1 for b in (0,1,3))
            f.write(f'#{t-start}\n')
            for i, value in enumerate(values):
                if old[i]==value:
                    continue
                fmt = f'b{value:b} ' if fields[i][1]>1 else str(value)
                f.write(fmt+chr(65+i)+'\n')
            old = values
    for i in (11,12,13,0,1,4,3,2,5,6,7,8,9,10):
        name,width = fields[i]
        preset.append('@22' if i==0 else '@28' if width<=3 else '@24')
        preset.append('soc.'+name+(f'[{width-1}:0]' if width>1 else ''))
    (out/'soc_selftest.gtkw').write_text('\n'.join(preset)+'\n',encoding='ascii',newline='\n')
    print(f"PASS SoC VCD: t0={start} ns, sampled DTCM CCR {changes(4)}, hardware CCR and six pads low")


def write_live_trace(src, out):
    """Simulated board wrapper, real CPU control. Keep pin data separate from the PWM core."""
    fields = _base_fields()
    rows = [list(map(int, line.split())) for line in src.read_text().splitlines()]
    if not rows or any(len(r)!=19 or any(r[-3:]) for r in rows):
        raise ValueError("Absent probes or nonzero gate pad")
    start = next(r[0] for r in rows if r[12])
    stop = next(r[0] for r in rows if r[9])
    acks = [(r[6], r[7], r[13]) for i,r in enumerate(rows) if r[8] and not rows[i-1][8]]
    changes = [v for v,_ in groupby(r[13] for r in rows if r[12])]
    if (acks != [(159,0,120),(160,1,130),(240,2,130),(0,0,100)] or
            changes != [120,130,100,110] or not rows[-1][11] or
            any(not r[9] or r[14] or r[15] for r in rows if r[0]>=stop)):
        raise ValueError(f"Unexpected ADC/control/BREAK: {acks} {changes}")
    _export(out,'soc_guard',fields,rows,f'E203 guarded dry-run, UART, RUN at {start} ns and TRIP at {stop} ns')
    print(f"PASS SoC ADC trace: RUN {start} ns, TRIP {stop} ns, (peak, level, CCR) {acks}")


def _base_fields():
    return [('adc_model_u',12), ('adc_model_v',12), ('adc_model_w',12),
              ('frame',1), ('armed',1), ('peak',12), ('level',2), ('ack',1),
              ('adc_trip',1), ('motor_watchdog',1), ('core_fault',4), ('running',1),
              ('ccr_u',17), ('hi_on',3), ('lo_on',3), ('pad_oe',1), ('hin_pad',3), ('lin_pad',3)]


def write_drive_trace(src, out, case):
    """Only simulated pads. Independent from internal-only DRYRUN evidence."""
    rows = [list(map(int, line.split())) for line in src.read_text().splitlines()]
    fields = _base_fields() + [('hall_pad',3), ('hall',3), ('phase_valid',1), ('phase_cmd',6),
                               ('s2',1), ('reset',1), ('locked_bus',1), ('pause_sys20',1),
                               ('startup_level',2), ('tune_hold',8), ('tune_reduce',9)]
    if not rows or any(len(r)!=len(fields)+1 for r in rows):
        raise ValueError('Missing SoC drive samples')
    if any(a[0]>=b[0] for a,b in zip(rows,rows[1:])):
        raise ValueError('Non-monotone SoC timestamps')
    for r in rows:
        if any(not 0 <= v < 1<<w for v,(_,w) in zip(r[1:],fields)):
            raise ValueError('Out of range SoC trace value')
        if r[17]&r[18] or ((r[17] or r[18]) and
                (not all(r[i] for i in (5,12,16,21)) or any(r[i] for i in (9,10,11,23,24)))):
            raise ValueError('Unpermitted gate')
    active = [r for r in rows if r[17] and r[18]]
    if not active or any(rows[-1][16:19]):
        raise ValueError('Missing powered pair or missing final inhibit')
    if case in ('drive-4130','drive-tuned'):
        tuned = case=='drive-tuned'
        acks = [r for i,r in enumerate(rows) if r[8] and not rows[i-1][8] and r[16]]
        expected = [(461,2,120,2)] + [(0,0,90+10*j,0) for j in range(9)]
        expected += [(167,1,180+(10*j if tuned else 0),0 if tuned else 1) for j in range(10)]
        if ([(r[6],r[7],r[13],r[27]) for r in acks] != expected or
                any(r[28:] != [170 if tuned else 160,240] or r[9] for r in acks)):
            raise ValueError('Unexpected fixed/startup level, threshold or duty on captured replay')
    if case=='drive-stop':
        sequence = [h for h,_ in groupby(r[20] for r in active)]
        if sequence!=[5,4,6,2,3,1,5] or active[-1][0]-active[0][0]<=80000000:
            raise ValueError('CW sectors or continuous drive duration')
        if not any(r[12] and r[14] and not r[16] and r[0]>active[-1][0] for r in rows):
            raise ValueError('Missing internal-only DRYRUN after normal STOP')
    elif case=='drive-run':
        if active[-1][0]-active[0][0]<=3100000000 or any(r[9] or r[10] or r[11] for r in rows):
            raise ValueError('Incomplete or faulted extended run')
    elif case in ('drive-stall','drive-limit'):
        acks = [r for i,r in enumerate(rows) if r[8] and not rows[i-1][8]]
        n = 25 if case=='drive-stall' else 10
        expected = ([(0,0,120+10*k) for k in range(n)] if n==25 else
                    [(470 if k else 471,2,max(0,120-30*k)) for k in range(n)])
        if ([(r[6],r[7],r[13]) for r in acks]!=expected or
                any(r[9] or r[10] for r in rows)):
            raise ValueError('Unexpected supervisory protection trace')
    elif case=='drive-trip':
        changes = [v for v,_ in groupby(r[13] for r in rows if r[12])]
        if changes!=[120,130,100,110] or not rows[-1][9]:
            raise ValueError('Unexpected guarded drive response')
    elif case=='drive-watchdog':
        if not any(r[26] and r[10] and not r[9] for r in rows) or not rows[-1][9]:
            raise ValueError('Watchdog failed with sys20 stopped or ADC trip missing on resume')
    elif case=='drive-s2' and not any(r[23] for r in rows):
        raise ValueError('S2 not exercised')
    elif case=='drive-reset' and not rows[-1][24]:
        raise ValueError('Reset not exercised')
    elif case=='drive-hall' and not any(r[20]==7 and (r[11]&2) for r in rows):
        raise ValueError('Invalid Hall fault missing')
    stem='soc_'+case.replace('-','_')
    _export(out,stem,fields,rows,f'Verilator E203 {case} simulation, first driven pair {active[0][0]} ns')
    print(f'PASS {stem}.vcd, first driven pair {active[0][0]} ns, last {active[-1][0]} ns',flush=True)


def _export(out,stem,fields,rows,description):
    preset=[f'[dumpfile] "{stem}.vcd"']
    with (out/(stem+'.vcd')).open('w', encoding='ascii', newline='\n') as f:
        f.write(f'$comment {description} $end\n')
        f.write('$timescale 1ns $end\n$scope module soc $end\n')
        for i,(name,width) in enumerate(fields):
            suffix = f' [{width-1}:0]' if width>1 else ''
            f.write(f'$var wire {width} {chr(65+i)} {name}{suffix} $end\n')
            preset.extend(['@28' if width<=1 or width in (3,4) else '@24',
                           'soc.'+name+suffix.replace(' ','')])
        f.write('$upscope $end\n$enddefinitions $end\n')
        old = [None]*len(fields)
        for t, *values in rows:
            f.write(f'#{t}\n')
            for i, value in enumerate(values):
                if old[i]!=value:
                    fmt = f'b{value:b} ' if fields[i][1]>1 else str(value)
                    f.write(fmt+chr(65+i)+'\n')
            old = values
    (out/(stem+'.gtkw')).write_text('\n'.join(preset)+'\n',encoding='ascii',newline='\n')
