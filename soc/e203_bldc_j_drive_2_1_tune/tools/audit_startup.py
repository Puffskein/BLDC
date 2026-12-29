"""Compare the saved E203 control log and VCD at each ADC_LIMIT read."""
from pathlib import Path
import argparse
from check_drive_waves import audit, rows
from startlog import last_reply


def require(ok, message):
    if not ok:
        raise ValueError(message)


def verify(folder, name):
    audit(folder, name)
    log = folder / ('uart_drive-' + name + '.log')
    if not log.is_file():
        log = folder / ('drive-' + name + '.log')
    with log.open(encoding='utf-8-sig') as f:
        _, n, ticks = last_reply(f, 'STARTLOG')
    samples = []
    prev_ack = trip = False
    for _, r in rows(folder / ('soc_drive_' + name + '.vcd')):
        if r['ack'] and not prev_ack and r['pad_oe']:
            samples.append(r)
        prev_ack = r['ack']
        trip |= bool(r['adc_trip'])
    cross = name == 'crossover'
    pair = (160 if name == '4130' else 170, 250 if cross else 240)
    require(n == len(samples) == (7 if cross else 20), 'missing control records')
    require(trip == cross, 'unexpected trip latch')
    streak = 0
    for i, (r, tick) in enumerate(zip(samples, ticks), 1):
        require((r['tune_hold'], r['tune_reduce']) == pair, 'TUNE readback mismatch')
        startup = not cross or i <= 5
        l1, l2 = pair if startup else (160, 240)
        pk = r['peak']
        lv = 2 if pk >= l2 else int(pk >= l1)
        streak = streak + 1 if lv else 0
        require(lv == r['startup_level' if startup else 'level'], 'severity mismatch')
        expected = dict(T=i, CCR=r['ccr_u'], PK=pk, LV=lv, CNT=streak, H=r['hall'],
                        S=2 if startup else 3)
        if i < n:
            expected['NEXT'] = samples[i]['ccr_u']
        else:
            expected['NEXT'] = {'4130': 0, 'tuned': 280, 'crossover': 130}[name]
        for key, value in expected.items():
            require(tick[key] == value, f'{name} T={i} {key}: {tick[key]} != {value}')
    print(f'PASS {name} {n} UART control records vs ADC_LIMIT and pad traces')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('folder', nargs='?', type=Path,
                        default=Path(__file__).resolve().parents[1] / 'verification')
    folder = parser.parse_args().folder
    for scenario in ('4130', 'tuned', 'crossover'):
        verify(folder, scenario)
