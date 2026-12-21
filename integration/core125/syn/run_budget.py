#!/usr/bin/env python3
"""Optional 2 ns extra setup budget at nominal 100 MHz. No relaxed checks."""
from pathlib import Path
import argparse
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
DEST = ROOT/'verification'/'budget'
parser = argparse.ArgumentParser()
parser.add_argument('--gw-sh', help='Gowin gw_sh for a fresh P&R run')
opt = parser.parse_args()
with tempfile.TemporaryDirectory(prefix='budget_') as temp:
    work = Path(temp)
    for sub in ('rtl','syn'):
        shutil.copytree(ROOT/sub, work/sub, ignore=shutil.ignore_patterns('impl', '__pycache__'))
    src = work/'syn/timer_pnr.sdc'
    text = src.read_text(encoding='utf-8')
    key = 'set_clock_uncertainty -setup 0.200 '
    if text.count(key)!=1:
        raise ValueError('Check the nominal 0.200 ns setup uncertainty')
    src.write_bytes(text.replace(key, 'set_clock_uncertainty -setup 2.200 ').encode())
    cmd = [sys.executable,'-B','-X','utf8','syn/run_core_timing.py','--mhz','100']
    folder = work/'verification/core/timing/100'
    if opt.gw_sh:
        cmd += ['--gw-sh',str(Path(opt.gw_sh).resolve())]
    else:
        shutil.copytree(DEST,folder)
    r = subprocess.run(cmd,cwd=work)
    if opt.gw_sh and (folder/'core.tr').exists():
        shutil.copytree(folder,DEST,dirs_exist_ok=True)
    sys.exit(r.returncode)
