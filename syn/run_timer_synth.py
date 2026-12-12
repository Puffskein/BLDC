#!/usr/bin/env python3
"""Reproducible standalone Gowin synthesis; no placement or bitstream."""
from pathlib import Path
import argparse
import hashlib
import json
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--gw-sh', default=shutil.which('gw_sh'))
    parser.add_argument('--build-dir', help='Optional ASCII-only build path; default: unique system temp directory')
    args = parser.parse_args()
    if not args.gw_sh:
        parser.error('Provide --gw-sh /path/to/Gowin/IDE/bin/gw_sh')
    # Gowin 1.9.11 Windows synthesis cannot read project paths containing Chinese.
    build = Path(args.build_dir).resolve() if args.build_dir else Path(tempfile.mkdtemp(prefix='bldc_timer_syn_'))
    if not str(build).isascii():
        parser.error('Gowin requires an ASCII-only --build-dir')
    report = ROOT/'verification/timer/synthesis'
    build.mkdir(parents=True, exist_ok=True)
    report.mkdir(parents=True, exist_ok=True)
    summary = report/'summary.json'
    summary.write_text('{"status":"RUNNING"}\n', encoding='utf-8')
    sources = ['rtl/bldc_timer.sv', 'rtl/bldc_pwm.sv',
               'sim/bldc_timer_pwm_harness.sv', 'syn/timer.sdc']
    for source in sources:
        shutil.copy2(ROOT/source, build/Path(source).name)
    entries = '\n'.join(f'<File path="{Path(p).name}" type="file.{"sdc" if p.endswith(".sdc") else "verilog"}" enable="1" />' for p in sources)
    (build/'timer.gprj').write_text(f'''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE gowin-fpga-project>
<Project><Template>FPGA</Template><Version>5</Version>
<Device name="GW5A-25A" pn="GW5A-LV25MG121NC1/I0">gw5a25a-002</Device>
<FileList>{entries}</FileList></Project>
''', encoding='utf-8')
    (build/'run.tcl').write_text('''open_project timer.gprj
set_option -top_module bldc_timer_pwm_harness
set_option -verilog_std sysv2017
set_option -frequency 100
set_option -output_base_name timer
run syn
exit
''', encoding='utf-8')
    try:
        proc = subprocess.run([args.gw_sh, 'run.tcl'], cwd=build, input='',
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=300)
        output = proc.stdout.decode('utf-8', errors='replace')
        (report/'console.log').write_text(output, encoding='utf-8')
        products = []
        for path in build.rglob('*'):
            if path.is_file() and path.suffix.lower() in ('.rpt', '.html', '.txt', '.log'):
                target = report/path.relative_to(build)
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(path, target)
                products.append(target.relative_to(report).as_posix())
        netlists = list(build.rglob('timer.vg'))
        success = proc.returncode == 0 and bool(netlists)
        result = dict(status='PASS' if success else 'FAIL', exit_code=proc.returncode,
                      scope='Gowin synthesis only, GW5A-LV25MG121NC1/I0, global synthesis frequency 100 MHz',
                      build_directory=str(build),
                      post_route_timing='NOT RUN', reports=products,
                      sha256={p:hashlib.sha256((ROOT/p).read_bytes()).hexdigest() for p in sources + ['syn/run_timer_synth.py']})
        summary.write_text(json.dumps(result, indent=2)+'\n', encoding='utf-8')
        print(output)
        if not success:
            raise RuntimeError('Synthesis did not produce timer.vg; see console.log')
    except Exception as exc:
        if 'proc' not in locals():
            summary.write_text(json.dumps(dict(status='FAIL', error=str(exc)))+'\n', encoding='utf-8')
        raise


if __name__ == '__main__':
    main()
