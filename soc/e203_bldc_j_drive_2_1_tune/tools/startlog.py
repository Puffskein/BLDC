#!/usr/bin/env python3
"""Convert one saved J-DRIVE-2.1-TUNE controller log to CSV, offline.

python -B tools/startlog.py uart.txt --csv ticks.csv
python -B tools/startlog.py uart.txt --kind STARTLOG --csv ticks.csv

All replies are checked before export. The last matching reply wins. N counts
all recorded control ticks, including those omitted from a filtered LIMITLOG.
Missing filtered rows cannot be inferred from N. PK is in ADC counts. S is
the state before the control decision. Time is nominal, not a timestamp.
"""
import argparse
import csv
from pathlib import Path
import re
import sys

KEYS = 'T CCR NEXT PK LV CNT H RPM S'.split()
STATES = ('IDLE', 'CHECK', 'STARTUP', 'RAMP', 'RUN', 'FAULT')
LEVELS = ('OK', 'HOLD', 'REDUCE', 'TRIP')
HEADER = re.compile(r'(STARTLOG|LIMITLOG)\s+N=(\d+)')
ROW = re.compile(r'\s+'.join(k + r'=(\d+)' for k in KEYS))
# Match only log records. STARTPEAK also contains a T= field.
TOKEN = re.compile(r'(?<![A-Z0-9_])(?:END\s+(?:START|LIMIT)LOG\b|'
                   r'(?:START|LIMIT)LOG\s+N=|T=\d+\s+CCR=)')
RX = re.compile(r'\b[TE]?RX\s+\d+\s+ns:\s*$', re.I)


def replies(lines):
    """Yield (kind, total, rows). Reject truncated, interleaved and mixed replies."""
    kind = previous = fragment = None
    for number, line in enumerate(lines, 1):
        line = line.strip().lstrip('\ufeff')
        if not line:
            continue
        err = f'line {number}: '
        token = TOKEN.search(line)
        if not token:
            # Verilator can print the first character of the next line before
            # the preceding RX trace. Accept the tail only with its exact echo.
            if kind and not fragment and re.match(r'^(?:=\d+\s+CCR=|ND (?:START|LIMIT)LOG$)', line):
                fragment = ('T' if line[0] == '=' else 'E') + line
                continue
            if kind:
                raise ValueError(err + 'interrupted or malformed ' + kind)
            previous = None
            continue
        record = line[token.start():]
        echo = RX.search(line[:token.start()])
        if fragment and (not echo or fragment != record):
            raise ValueError(err + 'unmatched simulator echo')
        fragment = None
        if echo and previous == record:
            previous = None
            continue
        previous = None if echo else record
        header = HEADER.fullmatch(record)
        if header:
            if kind:
                raise ValueError(err + 'missing END ' + kind)
            kind, total = header[1], int(header[2])
            if total > 608:
                raise ValueError(err + 'N exceeds firmware buffer')
            rows = []
            continue
        if not kind:
            raise ValueError(err + 'missing log header')
        if record == 'END ' + kind:
            if kind == 'STARTLOG' and len(rows) != total:
                raise ValueError(err + f'expected {total} ticks, got {len(rows)}')
            yield kind, total, rows
            kind = None
            continue
        match = ROW.fullmatch(record)
        if not match:
            raise ValueError(err + 'bad row or mismatched END ' + kind)
        row = dict(zip(KEYS, map(int, match.groups())))
        tick, level = row['T'], row['LV']
        last = rows[-1]['T'] if rows else 0
        if not last < tick <= total or (kind == 'STARTLOG' and tick != last + 1):
            raise ValueError(err + f'invalid tick {tick} after {last}, N={total}')
        if level > 3 or (kind == 'LIMITLOG' and level == 0):
            raise ValueError(err + f'invalid LV={level} in {kind}')
        if (row['H'] > 7 or row['S'] >= len(STATES) or row['PK'] > 4095 or
                row['CNT'] > 255 or max(row[k] for k in ('CCR', 'NEXT', 'RPM')) > 65535):
            raise ValueError(err + 'out-of-range log field')
        rows.append(row)
    if kind:
        raise ValueError('incomplete reply, missing END ' + kind)


def last_reply(lines, select=None):
    result = None
    for reply in replies(lines):
        if select is None or reply[0] == select:
            result = reply
    if result is None:
        raise ValueError('no complete ' + (select or 'STARTLOG/LIMITLOG') + ' reply')
    return result


def write_csv(stream, reply):
    kind, total, rows = reply
    writer = csv.writer(stream, lineterminator='\n')
    writer.writerow(['kind', 'N', *KEYS, 'nominal_ms', 'hall_cba', 'state', 'action'])
    for row in rows:
        # 391 CLINT counts per tick at 20 MHz / 512.
        writer.writerow([kind, total, *(row[k] for k in KEYS),
                         f"{row['T'] * 10.0096:.4f}", f"{row['H']:03b}",
                         STATES[row['S']], LEVELS[row['LV']]])


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('log', help='UTF-8 transcript or - for stdin')
    parser.add_argument('--kind', type=str.upper, choices=['STARTLOG', 'LIMITLOG'])
    parser.add_argument('--csv', default='-', help='CSV destination (default stdout)')
    args = parser.parse_args()
    try:
        if args.log == '-':
            reply = last_reply(sys.stdin, args.kind)
        else:
            src = Path(args.log)
            if args.csv != '-' and Path(args.csv).exists() and src.samefile(args.csv):
                raise ValueError('CSV would overwrite the transcript')
            with src.open(encoding='utf-8-sig') as f:
                reply = last_reply(f, args.kind)
        if args.csv == '-':
            write_csv(sys.stdout, reply)
        else:
            with Path(args.csv).open('w', encoding='utf-8-sig', newline='') as f:
                write_csv(f, reply)
        print(f'{reply[0]} N={reply[1]} exported={len(reply[2])}', file=sys.stderr)
    except (ValueError, OSError) as exc:
        parser.error(str(exc))


if __name__ == '__main__':
    main()
