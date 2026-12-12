#!/usr/bin/env python3
"""Real CDC + timer/PWM consumer integration, with a test-only core controller."""
import hashlib
import json
from run_timer_checks import ROOT, BUILD, REPORT, SOURCES, execute


def main():
    BUILD.mkdir(parents=True, exist_ok=True)
    REPORT.mkdir(parents=True, exist_ok=True)
    summary = REPORT/'integration_summary.json'
    summary.write_text('{"status":"RUNNING"}\n', encoding='utf-8')
    inputs = ['rtl/bldc_cdc_sync.sv', 'rtl/bldc_cdc_mailbox.sv', 'rtl/bldc_cdc.sv',
              *SOURCES[:3], 'sim/tb_bldc_timer_cdc.sv']
    try:
        execute(['iverilog', '-g2012', '-Wall', '-s', 'tb_bldc_timer_cdc',
                 '-o', 'sim/build_timer/integration.vvp', *inputs], 'integration_compile')
        output, seconds = execute(['vvp', 'sim/build_timer/integration.vvp'], 'integration')
        if sum(line.startswith('PASS:') for line in output.splitlines()) != 1:
            raise RuntimeError('Missing unique integration PASS')
        tracked = inputs+['sim/run_timer_cdc_checks.py', 'sim/run_timer_checks.py']
        result = dict(status='PASS', seconds=seconds,
                      scope='real CDC + real timer/PWM, test-only core controller',
                      result=output.splitlines()[0],
                      sha256={p:hashlib.sha256((ROOT/p).read_bytes()).hexdigest() for p in tracked})
        summary.write_text(json.dumps(result, indent=2)+'\n', encoding='utf-8')
        print(output, end='')
    except Exception as exc:
        summary.write_text(json.dumps(dict(status='FAIL', error=str(exc)))+'\n', encoding='utf-8')
        raise


if __name__ == '__main__':
    main()
