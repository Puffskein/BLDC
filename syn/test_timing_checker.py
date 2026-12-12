#!/usr/bin/env python3
"""Ensure report checker rejects bad timing and missing/disabled constraints."""
import json
from pathlib import Path
import shutil
import tempfile
from check_timer_timing import inspect, ROOT, REPORT


def main():
    original=(REPORT/'impl/pnr/timer.tr').read_text(encoding='utf-8')
    cases=[
        ('hold_violation','<Numbers of Hold Violated Endpoints>:0','<Numbers of Hold Violated Endpoints>:1'),
        ('negative_setup','  1             1.784        dut/timer/count_o_2_s1/Q','  1             -0.010       dut/timer/count_o_2_s1/Q'),
        ('inactive_constraint','TC_INPUT_DELAY         Actived','TC_INPUT_DELAY         Inactive'),
        ('missing_constraint','set_output_delay -clock clk_motor -max 2.000','set_output_delay -clock clk_motor -max 3.000'),
    ]
    results=[]
    for name,old,new in cases:
        if old not in original: raise RuntimeError('Mutation anchor missing: '+name)
        build=Path(tempfile.mkdtemp(prefix='bldc_sta_negative_'))
        (build/'impl/pnr').mkdir(parents=True)
        (build/'impl/pnr/timer.tr').write_text(original.replace(old,new,1),encoding='utf-8')
        shutil.copy2(REPORT/'impl/pnr/timer.rpt.txt',build/'impl/pnr/timer.rpt.txt')
        try:
            inspect(build)
        except RuntimeError as exc:
            results.append(dict(case=name,status='PASS',rejected=str(exc)))
        else:
            raise RuntimeError('Checker accepted defect: '+name)
    (REPORT/'checker_negative_tests.json').write_text(json.dumps(results,indent=2)+'\n',encoding='utf-8')
    print('TIMING CHECKER PASS: four intentional report defects rejected')


if __name__=='__main__':
    main()
