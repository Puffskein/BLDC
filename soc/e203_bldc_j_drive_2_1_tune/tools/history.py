#!/usr/bin/env python3
"""Decode saved J-DRIVE-2.1-TUNE UART HISTORY replies. No serial I/O."""
import argparse
import csv
import re
import sys
from pathlib import Path

CAUSES = "OVER FRAME RAIL STALE SYNC LINK INJECT CPU OTHER".split()
# Allow timestamped UART assistant prefixes. The simulator also echoes each
# raw line as "RX <time> ns: ...". A single character of the next response
# may already be on that line, e.g. HRX or ERX. Suppress only exact echoes.
TOKEN = re.compile(r'(?<![A-Z0-9_])(HISTORY\s*=|H[0-9A-F]{2}\s*=|END HISTORY\b)(.*)$', re.I)
BODY = re.compile(r'[0-9A-F]{8}(?:\s*,\s*[0-9A-F]{8}){3}', re.I)
RX = re.compile(r'\b[HE]?RX\s+\d+\s+ns:\s*$', re.I)
FIELDS = ('dump bank addr trigger timeout seq frame mask cause post drive sync pend ccr '
          'mon cal context run slot tick10ns hall_cba hall_ok hall_seq phase_ok hi_wvu lo_wvu permit '
          'raw_u raw_v raw_w zero_u zero_v zero_w du dv dw u_mA_nom v_mA_nom w_mA_nom').split()


def packets(lines):
    """Accept one or more complete replies. Refuse a truncated or spliced dump."""
    header = last = None
    for number, line in enumerate(lines, 1):
        match = TOKEN.search(line.strip())
        if not match:
            continue
        tag, body = match.groups()
        tag = tag.strip('= ').upper()
        token = (tag, body.strip().upper())
        if token == last and RX.search(match.string[:match.start()]):
            last = None
            continue
        last = token
        if tag == 'END HISTORY':
            if header is None or body.strip():
                raise ValueError(f'line {number}: unexpected footer')
            yield header, rows
            header = None
            continue
        if not BODY.fullmatch(body.strip()):
            raise ValueError(f'line {number}: expected four 8-digit hexadecimal words')
        words = [int(item, 16) for item in body.split(',')]
        if tag == 'HISTORY':
            if header is not None:
                raise ValueError(f'line {number}: previous dump missing END HISTORY')
            header, rows = words, []
        elif header is None:
            raise ValueError(f'line {number}: row without HISTORY header')
        else:
            rows.append((int(tag[1:], 16), sum(w << (32*i) for i, w in enumerate(words))))
    if header is not None:
        raise ValueError('incomplete dump, missing END HISTORY')


def ma(delta):
    # Same rounding as adc_units.h, including negative half-centi-mA values.
    centi = (abs(delta)*16500 + 512) // 1024
    return f'{"-" if delta < 0 else ""}{centi//100}.{centi%100:02d}'


def sample(x, zero):
    def bits(shift, width=1):
        return (x >> shift) & ((1 << width) - 1)

    frame, mask, cal, mon = bits(120), bits(111, 9), bits(126), bits(127)
    causes = '+'.join(name for i, name in enumerate(CAUSES) if mask & (1 << i))
    context = frame and bits(45)
    row = dict(seq=bits(84, 16) if frame else None, frame=frame, mask=mask,
               cause=causes or ('VALID' if frame and cal else 'UNCAL' if frame else 'EVENT'),
               post=bits(121), drive=bits(122), sync=bits(125), pend=bits(123),
               ccr=bits(100, 11) if bits(124) else None, mon=mon, cal=cal, context=context)
    if context:
        tick, slot = bits(28, 14), bits(42, 3)
        if tick >= 10000 or slot != tick // 2000:
            raise ValueError(f'ADC SEQ {row["seq"]}: inconsistent slot {slot}, tick {tick}')
        row.update(run=bits(27), slot=slot, tick10ns=tick,
                   hall_cba=f'{bits(16, 3):03b}', hall_ok=bits(19), hall_seq=bits(0, 16),
                   phase_ok=bits(46), hi_wvu=f'{bits(20, 3):03b}', lo_wvu=f'{bits(23, 3):03b}',
                   permit=bits(26))
    for i, phase in enumerate('uvw'):
        row['zero_'+phase] = zero[i]
        if frame:
            raw = bits(48 + i*12, 12)
            row['raw_'+phase] = raw
            # A valid post-trip sample can still be observed. Never scale a
            # missing, bad, or uncalibrated conversion, even if its RAW is quiet.
            if cal and mask in (0, 1):
                delta = raw - zero[i]
                row['d'+phase] = delta
                row[phase+'_mA_nom'] = ma(delta)
    return row


def decode(lines):
    dumps = []
    for num, (header, rows) in enumerate(packets(lines), 1):
        a, b, z0, z1 = header
        zero = (z0 & 4095, (z0 >> 12) & 4095, z1 & 4095)
        if z0 >> 24 or z1 >> 12 or (a | b) & 0x80001fff:
            raise ValueError(f'dump {num}: busy or malformed header')
        decoded = []
        cursor = 0
        for bank, h, base in [('A', a, 0), ('B', b, 32)]:
            count, ptr, mark = (h >> 24) & 63, (h >> 19) & 31, (h >> 14) & 31
            hit, timeout = (h >> 30) & 1, (h >> 13) & 1
            if count > 32 or (count < 32 and ptr != count):
                raise ValueError(f'dump {num} {bank}: impossible count or write pointer')
            order = [(ptr-count+i) % 32 for i in range(count)]
            if (hit and mark not in order) or (timeout and not hit):
                raise ValueError(f'dump {num} {bank}: invalid trigger index or timeout')
            previous = None
            for offset in order:
                addr = base + offset
                if cursor == len(rows) or rows[cursor][0] != addr:
                    raise ValueError(f'dump {num}: missing or out of order, expected H{addr:02X}')
                row = sample(rows[cursor][1], zero)
                cursor += 1
                row.update(dump=num, bank=bank, addr=f'H{addr:02X}',
                           trigger=int(hit and offset == mark), timeout=timeout)
                if row['frame']:
                    if previous is not None and row['seq'] != (previous + 1) % 65536:
                        raise ValueError(f'dump {num} {row["addr"]}: ADC SEQ {previous} -> {row["seq"]}')
                    previous = row['seq']
                elif not row['trigger']:
                    raise ValueError(f'dump {num} {row["addr"]}: missing frame outside trigger')
                decoded.append(row)
        if cursor != len(rows):
            raise ValueError(f'dump {num}: {len(rows)-cursor} unexpected extra rows')
        dumps.append((zero, decoded))
    if not dumps:
        raise ValueError('no HISTORY reply found')
    return dumps


def show(dumps):
    print('* trigger    A first drive >=400 counts    B trip/disarm    HI/LO logic commands (WVU)')
    print('tick = 10 ns, free running when RUN=0. mA nominal only (3.3 V, 0.1 ohm, gain 50).')
    for n, (zero, rows) in enumerate(dumps, 1):
        print(f'#{n} ZERO={zero}    A={sum(r["bank"]=="A" for r in rows)} B={sum(r["bank"]=="B" for r in rows)}')
        if not rows:
            continue
        for bank in sorted({r['bank'] for r in rows if r['timeout']}):
            print(f'WARNING {bank}: post-trigger acquisition timed out. Tail is incomplete.')
        print('  ID    SEQ  S TICK CBA  HSEQ HI  LO  EN RUN MON POST  CCR        dU,dV,dW           mA_nom(U,V,W)  CAUSE')
        for r in rows:
            def val(key):
                v = r.get(key)
                return '-' if v is None else str(v)

            delta = ','.join(f'{r["d"+p]:+d}' for p in 'uvw') if 'du' in r else '-'
            amps = ','.join(r[p+'_mA_nom'] for p in 'uvw') if 'du' in r else '-'
            print(f'{"*" if r["trigger"] else " "}{r["bank"]} {r["addr"]} {val("seq"):>5} '
                  f'{val("slot")} {val("tick10ns"):>4} {val("hall_cba"):>3} {val("hall_seq"):>5} '
                  f'{val("hi_wvu"):>3} {val("lo_wvu"):>3}  {val("permit")}   {val("run")} '
                  f'  {r["mon"]}    {r["post"]} {val("ccr"):>4} {delta:>17} {amps:>23}  {r["cause"]}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('log', help='UTF-8 serial transcript, or - for stdin')
    parser.add_argument('--csv', type=Path, help='write all decoded fields as UTF-8 CSV')
    args = parser.parse_args()
    try:
        if args.log == '-':
            dumps = decode(sys.stdin)
        else:
            log = Path(args.log)
            if args.csv and (log.resolve() == args.csv.resolve() or
                             (args.csv.exists() and log.samefile(args.csv))):
                parser.error('refusing to overwrite the input log')
            with log.open(encoding='utf-8-sig') as stream:
                dumps = decode(stream)
        if args.csv:
            with args.csv.open('w', encoding='utf-8-sig', newline='') as stream:
                writer = csv.DictWriter(stream, FIELDS)
                writer.writeheader()
                for _, rows in dumps:
                    writer.writerows(rows)
        show(dumps)
    except (ValueError, OSError) as error:
        parser.error(str(error))


if __name__ == '__main__':
    main()
