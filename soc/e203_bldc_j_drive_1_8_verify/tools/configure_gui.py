"""Generate the Gowin 1.9.9.03 GUI profile before opening this project.
Do not overwrite an existing configuration or invoke programming tools.
"""
from check_board import ROOT, BOARD, BASE, check
import json
import sys

def main():
    check()
    cfg = json.loads((BOARD/'gowin_gui_template.json').read_text(encoding='utf8'))
    cfg['IncludePath'] = [(ROOT/'rtl'/folder).as_posix() for folder in ['core','bldc']]
    if (cfg['OUTPUT_BASE_NAME'] != BASE or cfg['TopModule'] != 'e203_primer25k_top' or
        not cfg['CPU'] or not cfg['Run_Timing_Driven'] or cfg['Verilog_Standard'] != 'Vlg_Std_Sysv2017'):
        sys.exit('Inconsistent GUI configuration template')
    dest = BOARD/'impl'/(BASE+'_process_config.json')
    dest.parent.mkdir(exist_ok=True)
    if dest.exists():
        current = json.loads(dest.read_text(encoding='utf-8-sig'))
        keys = ['IncludePath','OUTPUT_BASE_NAME','TopModule','CPU','Verilog_Standard',
                'Run_Timing_Driven','Place_Option','Route_Option']
        changed = [k for k in keys if current.get(k)!=cfg[k]]
        if changed:
            sys.exit('Kept existing GUI configuration. Review in IDE: '+', '.join(changed))
        print('Existing GUI configuration matches core options. Kept unchanged.')
    else:
        with dest.open('x',encoding='utf8',newline='\n') as f:
            json.dump(cfg,f,indent=1,ensure_ascii=False)
            f.write('\n')
    print('Open in Gowin Designer:', BOARD/(BASE+'.gprj'))
    print('Confirm CPU as GPIO, sysv2017 and include directories in Configuration.')
    print('This command does not run Gowin or program the board.')

if __name__=='__main__':
    main()
