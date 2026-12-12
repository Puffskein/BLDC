#!/usr/bin/env python3
"""Route the registered characterization fixture; never program a board."""
from pathlib import Path
import argparse
import hashlib
import json
import shutil
import subprocess
import tempfile
import check_timer_timing

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ['rtl/bldc_timer.sv', 'rtl/bldc_pwm.sv',
           'sim/bldc_timer_pwm_harness.sv', 'syn/bldc_timer_timing_top.sv',
           'syn/timer_pnr.sdc', 'syn/timer_pnr.cst']


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--gw-sh', default=shutil.which('gw_sh'))
    args = parser.parse_args()
    if not args.gw_sh:
        parser.error('Provide --gw-sh /path/to/IDE/bin/gw_sh')
    build = Path(tempfile.mkdtemp(prefix='bldc_timer_pnr_'))
    report = ROOT/'verification/timer/pnr'
    report.mkdir(parents=True, exist_ok=True)
    summary = report/'summary.json'
    summary.write_text('{"status":"RUNNING"}\n', encoding='utf-8')
    result = dict(status='FAIL', scope='registered standalone timer/PWM characterization fixture',
                  build_directory=str(build), clock_ns=10, setup_uncertainty_ns=0.2,
                  hold_uncertainty_ns=0.1, device='GW5A-LV25MG121NC1/I0',
                  sha256={p:hashlib.sha256((ROOT/p).read_bytes()).hexdigest()
                          for p in SOURCES+['syn/run_timer_pnr.py','syn/check_timer_timing.py']})
    try:
        for source in SOURCES:
            shutil.copy2(ROOT/source, build/Path(source).name)
        entries = []
        for source in SOURCES:
            kind = {'.sv':'verilog', '.sdc':'sdc', '.cst':'cst'}[Path(source).suffix]
            entries.append(f'<File path="{Path(source).name}" type="file.{kind}" enable="1" />')
        (build/'timer.gprj').write_text('''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE gowin-fpga-project>
<Project><Template>FPGA</Template><Version>5</Version>
<Device name="GW5A-25A" pn="GW5A-LV25MG121NC1/I0">gw5a25a-002</Device>
<FileList>'''+ '\n'.join(entries) + '</FileList></Project>\n', encoding='utf-8')
        (build/'run.tcl').write_text('''open_project timer.gprj
set_option -top_module bldc_timer_timing_top
set_option -verilog_std sysv2017
set_option -frequency 100
set_option -output_base_name timer
set_option -use_cpu_as_gpio 1
set_option -timing_driven 1
set_option -gen_text_timing_rpt 1
set_option -gen_sdf 1
run all
exit
''', encoding='utf-8')
        proc = subprocess.run([args.gw_sh, 'run.tcl'], cwd=build, input='',
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=600)
        output = proc.stdout.decode('utf-8', errors='replace')
        (report/'console.log').write_text(output, encoding='utf-8')
        result['exit_code'] = proc.returncode
        result['reports'] = []
        for path in build.rglob('*'):
            if path.is_file() and path.suffix.lower() in ('.rpt', '.html', '.txt', '.log', '.tr', '.sdc', '.cst', '.vg', '.sdf', '.tcl'):
                target = report/path.relative_to(build)
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(path, target)
                result['reports'].append(target.relative_to(report).as_posix())
        print(output)
        if proc.returncode or 'ERROR' in output or not list(build.rglob('*.tr')):
            raise RuntimeError('Implementation failed or text timing report missing; inspect console.log')
        check_timer_timing.main()
        result['status'] = 'PASS'
        result['timing_summary'] = 'timing_summary.json'
    except Exception as exc:
        result['error'] = str(exc)
        raise
    finally:
        summary.write_text(json.dumps(result, indent=2)+'\n', encoding='utf-8')


if __name__ == '__main__':
    main()
