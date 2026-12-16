#!/usr/bin/env python3
"""Run the existing integration/periph18_100 fixture with a disposable RTL overlay."""
from pathlib import Path
import argparse
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
p = argparse.ArgumentParser()
p.add_argument('--bldc', type=Path, default=ROOT.parents[1], help='Existing BLDC root with integration/periph18_100 and soc/e203')
args = p.parse_args()
base=args.bldc.resolve()
with tempfile.TemporaryDirectory(prefix='merged_') as temp:
    work=Path(temp)
    for sub in ('rtl','sim','tools','constraints'):
        shutil.copytree(base/'integration/periph18_100'/sub,work/sub)
    for src in (ROOT/'rtl').glob('*.sv*'):
        target=work/'rtl'/src.name
        if not target.is_file():
            raise FileNotFoundError(target)
        shutil.copyfile(src,target)
    subprocess.run([sys.executable,'-B','-X','utf8','sim/run.py','--soc',str(base/'soc/e203'),
                    '--out',str(ROOT/'verification/peripheral')],cwd=work,check=True)
