"""Offline tests. Run python -B tools/test_startlog.py -v."""
import csv
import io
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

if __package__:
    from . import startlog
else:
    import startlog


def row(t=1, lv=2):
    return f'T={t} CCR=120 NEXT=90 PK=461 LV={lv} CNT=1 H=5 RPM=0 S=2'


class StartLogTests(unittest.TestCase):
    def test_assistant_prefix_csv(self):
        lines = ['» STARTLOG', '[21:34:00.000] « STARTLOG N=1', '',
                 '2026-12-29 21:34:00 « ' + row(), '« END STARTLOG']
        stream = io.StringIO()
        startlog.write_csv(stream, startlog.last_reply(lines))
        result, = csv.DictReader(stream.getvalue().splitlines())
        self.assertEqual([result[k] for k in ('kind', 'T', 'CCR', 'NEXT', 'PK', 'LV',
                                               'nominal_ms', 'hall_cba', 'state', 'action')],
                         ['STARTLOG', '1', '120', '90', '461', '2',
                          '10.0096', '101', 'STARTUP', 'REDUCE'])

    def test_simulator_character_interleave(self):
        lines = ['PEAK=461 T=1 UNIT=COUNTS', 'TX 42 ns: STARTLOG', 'STARTLOG N=1',
                 'TRX 100 ns: STARTLOG N=1', row()[1:], 'ERX 101 ns: ' + row(),
                 'ND STARTLOG', 'RX 102 ns: END STARTLOG']
        actual = startlog.last_reply(lines)
        self.assertEqual(actual, startlog.last_reply(['STARTLOG N=1', row(), 'END STARTLOG']))
        lines[4] = row(2)[1:]
        with self.assertRaises(ValueError):
            startlog.last_reply(lines)

    def test_sparse_and_empty_limitlog(self):
        lines = ['LIMITLOG N=9', row(2), row(8, 1), 'END LIMITLOG']
        kind, n, ticks = startlog.last_reply(lines)
        self.assertEqual((kind, n, [r['T'] for r in ticks]), ('LIMITLOG', 9, [2, 8]))
        self.assertEqual(startlog.last_reply(['LIMITLOG N=8', 'END LIMITLOG']), ('LIMITLOG', 8, []))
        self.assertEqual(startlog.last_reply(['STARTLOG N=0', 'END STARTLOG']), ('STARTLOG', 0, []))

    def test_select_last_matching_complete(self):
        lines = ['STARTLOG N=1', row(), 'END STARTLOG', '» LIMITLOG', 'LIMITLOG N=1',
                 row(), 'END LIMITLOG', 'STARTLOG N=2', row(), row(2), 'END STARTLOG']
        self.assertEqual(startlog.last_reply(lines)[1], 2)
        self.assertEqual(startlog.last_reply(lines, 'LIMITLOG')[1], 1)
        with self.assertRaises(ValueError):
            startlog.last_reply(lines[:-1])

    def test_invalid_blocks(self):
        for body in ([], ['OK STOP'], [row(2), row()], [row(), row()], [row(), row(3)],
                     [row(), row(2, 4)], [row(), row(2)[:-1]], [row(), 'STARTLOG N=2'],
                     [row(), 'READY', row(2)], [row(), 'END LIMITLOG']):
            with self.subTest(body=body), self.assertRaises(ValueError):
                startlog.last_reply(['STARTLOG N=2', *body, 'END STARTLOG'])
        for body in ([row(1, 0)], [row(4)], [row(3), row(1)], [row(), row()]):
            with self.subTest(body=body), self.assertRaises(ValueError):
                startlog.last_reply(['LIMITLOG N=3', *body, 'END LIMITLOG'])
        for lines in (['ERR EMPTY'], ['STARTLOG N=609'], ['END STARTLOG'], [row()]):
            with self.subTest(lines=lines), self.assertRaises(ValueError):
                startlog.last_reply(lines)

    def test_stdin_kind_stdout(self):
        src = '\n'.join(['STARTLOG N=1', row(), 'END STARTLOG', 'LIMITLOG N=1', 'END LIMITLOG'])
        with patch.object(sys, 'argv', ['startlog.py', '-', '--kind', 'startlog']), \
                patch.object(sys, 'stdin', io.StringIO(src)), patch.object(sys, 'stderr', io.StringIO()), \
                patch.object(sys, 'stdout', io.StringIO()) as out:
            startlog.main()
            self.assertIn('STARTLOG,1,1,120,90,461', out.getvalue())

    def test_preserve_source(self):
        path = str(Path(__file__).resolve())
        with patch.object(sys, 'argv', ['startlog.py', path, '--csv', path]), \
                patch.object(sys, 'stderr', io.StringIO()) as err, self.assertRaises(SystemExit):
            startlog.main()
        self.assertIn('overwrite', err.getvalue())


if __name__ == '__main__':
    unittest.main()
