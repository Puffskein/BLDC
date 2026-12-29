"""Offline digital regressions. No programmer or serial port access."""
from pathlib import Path
import os, sys, subprocess
from check_board import ROOT, check

def run():
    check()
    out=ROOT/'sim/build/adc'
    out.mkdir(parents=True,exist_ok=True)
    env=dict(os.environ,TEMP='.',TMP='.',TMPDIR='.')
    logs=[]
    for unit in ('ads7866','adc_guard'):
        top='tb_'+unit
        exe=unit+'.vvp'
        cmd=['iverilog','-g2012','-Wall','-s',top,'-o',exe,
             '../../../rtl/bldc/bldc_'+unit+'.sv','../../../sim/'+top+'.sv']
        # Use a real stdin pipe even under non-interactive Windows shells.
        subprocess.run(cmd,cwd=out,input=b'',stdout=subprocess.PIPE,env=env,check=True)
        log=subprocess.check_output(['vvp','-N',exe,'+vcd'],cwd=out,env=env,text=True)
        print(log,end='')
        if 'PASS '+unit.lower() not in log.replace('ADS7866','ads7866') or 'ERROR:' in log:
            raise SystemExit('Missing '+unit+' pass marker')
        logs.append(log)
    subprocess.run(['iverilog','-g2012','-I../../../rtl/bldc','-s','tb_adc_regs','-o','adc_regs.vvp',
                    '../../../rtl/bldc/bldc_ads7866.sv','../../../rtl/bldc/bldc_adc_guard.sv',
                    '../../../rtl/bldc/bldc_regs.sv','../../../sim/tb_adc_regs.sv'],
                   cwd=out,input=b'',stdout=subprocess.PIPE,env=env,check=True)
    log=subprocess.run(['vvp','-N','adc_regs.vvp'],cwd=out,env=env,text=True,stdout=subprocess.PIPE)
    if log.returncode: raise SystemExit(log.stdout)
    log=log.stdout
    if 'PASS ADC_REGS' not in log or 'ERROR:' in log: raise SystemExit(log)
    print(log,end='')
    logs.append(log)
    log=subprocess.check_output([sys.executable,'-B','tools/run_drive_io.py','--vcd',
                                 'sim/build/adc/adc_trip.vcd'],cwd=ROOT,text=True)
    print(log,end='')
    if 'PASS simulated ADC:' not in log: raise SystemExit('No overcurrent result')
    logs.append(log)
    (out/'adc.log').write_text(''.join(logs),encoding='utf8')
    print('Waves and log in sim/build/adc')

if __name__=='__main__': run()
