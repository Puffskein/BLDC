"""Offline regression for HISTORY serial dumps. Synthetic data, no board I/O."""
import csv
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

import history


def packet(seq, raw=(1583, 2306, 2267), mask=0, post=False, valid=True, cal=True):
    # Test fixture mirrors the four separate MMIO registers (D4, D8, DC, E0).
    u, v, w = raw
    pos = 6124
    return [285 | 5 << 16 | 1 << 19 | 2 << 20 | 1 << 23 | 3 << 26 | (pos & 15) << 28,
            pos >> 4 | 3 << 10 | valid << 13 | 1 << 14 | u << 16 | (v & 15) << 28,
            v >> 4 | w << 8 | (seq & 4095) << 20,
            seq >> 12 | 120 << 4 | mask << 15 | 1 << 24 | post << 25 | 1 << 26 |
            1 << 28 | 1 << 29 | cal << 30 | (not post and cal and mask <= 1) << 31]


def line(tag, words):
    return tag + '=' + ','.join(f'{v:08X}' for v in words)


def dump(a=(), b=(), a_head=None, b_head=None):
    head = lambda count: count << 24 | (count & 31) << 19
    words = [head(len(a)) if a_head is None else a_head, head(len(b)) if b_head is None else b_head,
             2054 << 12 | 2054, 2055]
    result = [line('HISTORY', words)]
    for bank, data in enumerate((a, b)):
        for i, value in enumerate(data):
            addr = 32*bank + ((words[bank] >> 19)-len(data)+i) % 32
            result.append(line(f'H{addr:02X}', value))
    return result + ['END HISTORY']


class HistoryTest(unittest.TestCase):
    def test_words_prefixes_and_centima(self):
        rows = dump([packet(44247)])
        log = ['» HISTORY', ''] + ['[10:02:12] « ' + r + '\r\n' for r in rows]
        zero, (r,) = history.decode(log)[0]
        self.assertEqual(zero, (2054, 2054, 2055))
        self.assertEqual([r[k] for k in 'addr seq slot tick10ns hall_seq hall_cba hi_wvu lo_wvu permit run ccr'.split()],
                         ['H00', 44247, 3, 6124, 285, '101', '010', '001', 1, 1, 120])
        self.assertEqual([r['d'+p] for p in 'uvw'], [-471, 252, 212])
        self.assertEqual([r[p+'_mA_nom'] for p in 'uvw'], ['-75.89', '40.61', '34.16'])
        self.assertEqual(history.ma(-128), '-20.63')

    def test_wrapped_banks_and_simulator_echo(self):
        frames = [packet((65533+i) % 65536) for i in range(32)]
        head = 0x60000000 | (25 << 19) | (16 << 14)
        rows = dump(frames, frames, head, head)
        echoed = [line for r in rows for line in [r, '', 'RX 1234 ns: '+r]]
        result = history.decode(echoed + dump())
        self.assertEqual(len(result), 2)
        self.assertFalse(result[1][1])
        rows = result[0][1]
        self.assertEqual(len(rows), 64)
        self.assertEqual([r['addr'] for r in rows if r['trigger']], ['H10', 'H30'])
        self.assertEqual([r['seq'] for r in rows[:4]], [65533, 65534, 65535, 0])

    def test_simulator_interleaved_raw_text(self):
        header, row, end = dump([packet(8)])
        stream = [header, 'HRX 127 ns: '+header, row[1:], 'ERX 245 ns: '+row,
                  end[1:], 'RX 367 ns: '+end]
        self.assertEqual(history.decode(stream)[0][1][0]['seq'], 8)

    def test_invalid_event_and_after_trip(self):
        bank = [packet(27), [0, 0, 0, (64 << 15)], packet(28, post=True), packet(29, mask=4),
                packet(30, mask=2), packet(31, mask=16, valid=False), packet(32, cal=False),
                packet(33, raw=(1454, 2054, 2055), mask=1)]
        header = 0x40000000 | 8 << 24 | 8 << 19 | 1 << 14 | 1 << 13
        _, rows = history.decode(dump(b=bank, b_head=header))[0]
        self.assertTrue(rows[1]['trigger'] and rows[1]['timeout'])
        self.assertEqual(rows[1]['cause'], 'INJECT')
        self.assertIsNone(rows[1]['seq'])
        self.assertNotIn('raw_u', rows[1])
        self.assertEqual(rows[2]['du'], -471)
        self.assertEqual(rows[2]['mon'], 0)
        for i in (1, 3, 4, 5, 6):
            self.assertNotIn('u_mA_nom', rows[i])
        self.assertNotIn('hall_cba', rows[5])
        self.assertEqual(rows[7]['du'], -600)

    def test_incomplete_reordered_and_bad_input(self):
        data = dump([packet(1), packet(2)])
        for bad in ([], data[:-1], data[1:], data[:1]+data[2:], data[:-1]+data[2:],
                    [data[0], data[2], data[1], data[3]], [data[0], 'H00=7', data[3]],
                    data[:1]+data, dump([packet(1), packet(3)]), dump(a_head=0x80000000),
                    dump(a_head=33 << 24), dump(a_head=1 << 30)):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                history.decode(bad)

    def test_cli_csv_and_input_preserved(self):
        with tempfile.TemporaryDirectory() as d:
            src, dst = Path(d)/'uart.txt', Path(d)/'table.csv'
            data = '\n'.join(dump([packet(345)]))
            src.write_text(data, encoding='utf-8-sig')
            cmd = [sys.executable, '-B', history.__file__, str(src), '--csv']
            out = subprocess.check_output(cmd+[str(dst)], text=True)
            self.assertIn('-471,+252,+212', out)
            with dst.open(encoding='utf-8-sig', newline='') as f:
                row, = csv.DictReader(f)
            self.assertEqual((row['seq'], row['du'], row['hall_cba']), ('345', '-471', '101'))
            self.assertNotEqual(subprocess.run(cmd+[str(src)], capture_output=True).returncode, 0)
            self.assertEqual(src.read_text(encoding='utf-8-sig'), data)


if __name__ == '__main__':
    unittest.main()
