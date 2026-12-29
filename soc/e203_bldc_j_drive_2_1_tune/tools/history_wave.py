#!/usr/bin/env python3
"""Export an offline J-DRIVE 2.0 HISTORY reply as two sample-index GTKWave views."""
import argparse
from pathlib import Path

from history import decode


# Each record occupies four virtual display units. The intervening Xs are
# intentional: there are NO samples of gate commands between these records.
COMMANDS = tuple(f'{phase}_{side}_sample' for phase in 'uvw' for side in ('hi', 'lo'))
FIELDS = [
    ('record_index', 5), ('trigger', 1), ('seq', 16), ('frame', 1),
    ('delta_valid', 1), ('context', 1), ('slot', 3), ('tick10ns', 14),
    ('du', 13), ('dv', 13), ('dw', 13), ('ccr', 11), ('pend', 1),
    ('hall_cba', 3), ('hall_ok', 1), ('hall_seq', 16), ('phase_ok', 1),
    ('permit', 1), ('run', 1), ('sample_view', 1),
    *((name, 1) for name in COMMANDS),
    ('mask', 9), ('mon', 1), ('post', 1), ('drive', 1), ('sync', 1), ('cal', 1),
    ('timeout', 1), ('raw_u', 12), ('raw_v', 12), ('raw_w', 12),
    ('zero_u', 12), ('zero_v', 12), ('zero_w', 12),
]
# GTKWave: right-justified signed decimal (13-bit two's complement), binary,
# or unsigned decimal. No analogue interpolation between extracted values.
def style(name, width):
    if name in ('du', 'dv', 'dw'):
        return '@420'
    return '@28' if width == 1 or name == 'hall_cba' else '@24'


def export(out, bank, rows):
    stem = f'history_{bank}'
    vcd = out / (stem+'.vcd')
    layout = out / (stem+'.gtkw')
    desc = 'A first drive >=400 counts' if bank == 'A' else 'B hardware trip or disarm'
    preset = [f'[dumpfile] "{vcd.name}"', '[timestart] 0', '@200',
              '-Index only. No physical time. X between command snapshots.',
              '-'+desc+('' if rows else ' (EMPTY)')]
    ids = {}
    with vcd.open('w', encoding='ascii', newline='\n') as f:
        def emit(s):
            print(s, file=f)

        def value(name, width, number):
            if isinstance(number, str):
                number = int(number, 2)
            bits = 'x' if number is None else format(number & ((1 << width)-1), f'0{width}b')
            emit((bits if width == 1 else 'b'+bits+' ') + ids[name])

        emit('$comment HISTORY records only. Time labels are artificial. '
             'Unknown command between observations. ' + desc + ' $end')
        emit('$timescale 1 ns $end')
        emit(f'$scope module {stem} $end')
        for i, (name, width) in enumerate(FIELDS):
            ids[name] = f's{i}'
            suffix = f' [{width-1}:0]' if width > 1 else ''
            emit(f'$var wire {width} {ids[name]} {name}{suffix} $end')
            preset.extend([style(name, width), f'{stem}.{name}{suffix.strip()}'])
        emit('$upscope $end')
        emit('$enddefinitions $end')
        if not rows:
            emit('#0')
            for name, width in FIELDS:
                value(name, width, 0 if name == 'sample_view' else None)
            emit('#4')
        for index, row in enumerate(rows):
            emit(f'#{4*index}')
            data = dict(row, record_index=index, sample_view=1, delta_valid=int('du' in row))
            if row['context']:
                for bit, phase in enumerate('uvw'):
                    for side in ('hi', 'lo'):
                        data[f'{phase}_{side}_sample'] = row[side+'_wvu'][2-bit]
            for name, width in FIELDS:
                value(name, width, data.get(name))
            emit(f'#{4*index+3}')
            value('sample_view', 1, 0)
            for name in COMMANDS:
                value(name, 1, None)
        if rows:
            emit(f'#{4*len(rows)}')

    with layout.open('w', encoding='ascii', newline='\n') as f:
        f.write('\n'.join(preset)+'\n')
    trigger = next((i for i, r in enumerate(rows) if r['trigger']), 'none')
    print(f'{stem}: rows={len(rows)} trigger_index={trigger}   gtkwave {vcd.name} {layout.name}')
    if rows and rows[0]['timeout']:
        print(f'WARNING {stem}: post-trigger acquisition timed out.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('log', type=Path, help='UTF-8 log with complete HISTORY reply')
    parser.add_argument('--out', type=Path, default=Path('history_waves'), help='output directory')
    parser.add_argument('--dump', type=int, help='1-based reply number when multiple replies exist (default last)')
    args = parser.parse_args()
    try:
        with args.log.open(encoding='utf-8-sig') as f:
            dumps = decode(f)
        n = len(dumps) if args.dump is None else args.dump
        if not 1 <= n <= len(dumps):
            parser.error(f'--dump must be from 1 to {len(dumps)}')
        args.out.mkdir(parents=True, exist_ok=True)
        for bank in 'AB':
            for extension in ('vcd', 'gtkw'):
                path = args.out / f'history_{bank}.{extension}'
                if path.exists() and path.samefile(args.log):
                    parser.error('refusing to overwrite input')
        print(f'Dump {n}/{len(dumps)}. Use record_index. The time axis is artificial.')
        for bank in 'AB':
            export(args.out, bank, [r for r in dumps[n-1][1] if r['bank'] == bank])
    except (ValueError, OSError) as error:
        parser.error(str(error))


if __name__ == '__main__':
    main()
