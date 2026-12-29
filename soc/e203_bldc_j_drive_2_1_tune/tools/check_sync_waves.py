"""Read the two Icarus sync traces. Check the edges GTKWave should display."""
from pathlib import Path
from bisect import bisect_right
import argparse

ROOT = Path(__file__).resolve().parents[1]


def require(ok, why):
    if not ok:
        raise ValueError(why)


def read(file):
    ids, traces = {}, {}
    tick = 0
    with file.open(encoding='ascii') as stream:
        for line in stream:
            line = line.strip()
            if line.startswith('$timescale'):
                require(next(stream).strip() == '1ps', 'expected 1 ps VCD ticks')
            elif line.startswith('$var '):
                _, _, _, key, name, *_ = line.split()
                ids[key] = name
                traces[name] = []
            elif line.startswith('#'):
                tick = int(line[1:])
            elif line and line[0] in 'b01xz':
                val, key = line[1:].split() if line[0] == 'b' else (line[0], line[1:])
                traces[ids[key]].append((tick, -1 if set(val) - {'0', '1'} else int(val, 2)))
    return traces


def audit(file, nominal):
    traces = read(file)

    def at(signal, tick):
        seq = traces[signal]
        i = bisect_right(seq, (tick, 2**32)) - 1
        require(i >= 0, 'no data for ' + signal)
        return seq[i][1]

    def rising(signal, scenario):
        return [t for t, v in traces[signal] if v == 1 and at('scenario', t) == scenario]

    for s in (1, 2):
        start, = rising('running', s)
        trip, = rising('trip', s)
        sample = max(t for t in rising('hold_marker', s) if t < trip)
        require(at('stimulus', sample) == 600 and trip - sample == 13_520_000, 'trip latency')
        require(at('peak', trip) == 600 and at('level', trip) == 3, 'trip cause')
        require(at('lo', trip - 1) == 2 and at('hi', trip - 1) == 0, 'no return leg')
        require(at('pwm_trip', trip + 20_000) == 1 and not at('running', trip + 20_000), 'BREAK')
        for k in ('hi', 'lo'):
            require(at(k, trip) == 0 and at(k, start) == 0, k + ' inhibit')
            for t, v in traces[k]:
                if at('scenario', t) == s and (start <= t < start + 100_000_000 or t >= trip):
                    require(v == 0, k + ' enabled while inhibited')
        ticks = rising('ack', s)
        require(len(ticks) == 6, 'ACK count')
        for i, t in enumerate(ticks):
            if nominal:
                require(0 < t - start - (i+1)*10_009_600_000 <= 50_000, 'ACK schedule')
            row = [at(k, t) for k in ('step', 'peak', 'action', 'active_ccr', 'request_ccr')]
            require(row == [i+1, (20,159,160,240,10,600)[i], (0,0,1,2,0,3)[i],
                            (120,130,140,140,110,120)[i], (130,140,140,110,120,0)[i]], str(row))
        print(f'PASS {file.name} case {s}: hold {sample/1e6:.3f} us, trip {trip/1e6:.3f} us, '
              f'gate cut and 6 decisions checked')


if __name__ == '__main__':
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('path', type=Path, default=ROOT/'verification', nargs='?')
    args = ap.parse_args()
    for mode in ('sync_start', 'sync_control'):
        audit(args.path / (mode+'.vcd'), mode == 'sync_control')
