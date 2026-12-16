#!/usr/bin/env python3
"""Fault injection in disposable copies. A compile failure never counts as detection."""
from pathlib import Path
from tempfile import TemporaryDirectory
import os
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
# name, source, single substitution, expected independent checker diagnostic
CASES = [
    ("filter_short", "hall", "consecutive_q >= threshold_q", "consecutive_q+1'b1 >= threshold_q", "glitch"),
    ("clock_scale", "speed", "timestamp_q + 1'b1", "timestamp_q + 2'd2", "torn observation"),
    ("old_clear", "core", "!hall_unseen_q && !hall_update", "!hall_update", "old snapshot cleared"),
    ("duty_rate", "pwm_10khz", "skip_q <= MODULUS - rate_code_i;", "skip_q <= MODULUS - rate_code_i + 1'b1;", "Hall/period alignment"),
    ("weak_deadtime", "deadtime", "remaining_q <= dead_ticks_i;", "remaining_q <= dead_ticks_i - 1'b1;", "short dead time"),
    ("clear_wins", "irq", "(pending_o & ~clear_i) | event_set_i", "(pending_o | event_set_i) & ~clear_i", "period IRQ lost"),
]
def main():
    out=ROOT/'verification'/'sim'/'negative.log'
    out.parent.mkdir(parents=True,exist_ok=True)
    out.write_text("RUNNING\n",encoding='utf-8')
    log=[]
    for name,mod,old,new,reason in CASES:
        with TemporaryDirectory(prefix='negative_') as temp:
            work=Path(temp)
            for f in (ROOT/'rtl').glob('*.sv*'):
                shutil.copyfile(f,work/f.name)
            shutil.copyfile(ROOT/'sim/tb_joint.sv',work/'tb_joint.sv')
            source=work/('bldc_'+mod+'.sv')
            s=source.read_text(encoding='utf-8')
            if s.count(old)!=1:
                raise ValueError(name+' patch no longer unique')
            source.write_text(s.replace(old,new),encoding='utf-8')
            def run(command):
                return subprocess.run(command,cwd=work,capture_output=True,input=b'',timeout=90,
                                      env=dict(os.environ,TMP='.',TEMP='.',TMPDIR='.'))
            build=run(['iverilog','-g2012','-s','tb_joint','-o','x.vvp',
                       *sorted(f.name for f in work.glob('*.sv'))])
            if build.returncode:
                raise RuntimeError(build.stderr.decode(errors='replace'))
            sim=run(['vvp','x.vvp'])
            msg=(sim.stdout+sim.stderr).decode(errors='replace')
            if not sim.returncode or 'FATAL:' not in msg or reason not in msg:
                raise RuntimeError(name+' wrong outcome: '+msg[-500:])
            result='DETECTED '+name+' '+next(l for l in msg.splitlines() if 'FATAL:' in l)
            log.append(result)
            print(result,flush=True)
    out.write_text('\n'.join(log+['PASS: all six injected faults detected'])+'\n',encoding='utf-8')
if __name__=='__main__':
    main()
