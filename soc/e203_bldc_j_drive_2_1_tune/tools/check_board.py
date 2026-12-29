"""Check the J-DRIVE-2.1-TUNE board19 profile, project sources and ITCM seal."""
import csv
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
BOARD = ROOT / 'board19'
BASE = 'e203_bldc_drive_2_1_tune'


def require(ok, what):
    if not ok:
        raise ValueError(what)


def rtl_sources():
    tree = ET.parse(BOARD / (BASE + '.gprj'))
    require(tree.find('Device').get('pn') == 'GW5A-LV25MG121NC1/I0', 'Device changed')
    files = [(BOARD / x.get('path')).resolve().relative_to(ROOT)
             for x in tree.find('FileList') if x.get('enable') == '1']
    required = {p.relative_to(ROOT) for p in (ROOT/'rtl').rglob('*') if p.suffix in ('.sv','.v')}
    required.update(Path('board19') / name for name in ('e203_primer25k_top.v','primer25k.sdc','primer25k.cst'))
    require(len(files) == len(required) == 162 and set(files) == required, 'Review project file list')
    require(all((ROOT/f).is_file() for f in files) and (ROOT/'rtl/bldc/bldc_defs.svh').is_file(), 'Missing source')
    return [f.as_posix() for f in files if f.suffix in ('.sv','.v')]


def logic(path):
    text = (ROOT/path).read_text(encoding='utf8')
    # Assertions based on source fragments should only match actual logic.
    return re.sub(r'//[^\n]*|/\*.*?\*/', '', text, flags=re.S)


def check_metadata():
    cfg = json.loads((BOARD/'gowin_gui_template.json').read_text(encoding='utf8'))
    require(cfg['OUTPUT_BASE_NAME'] == BASE and cfg['TopModule'] == 'e203_primer25k_top' and
            cfg['CPU'] is True and cfg['Run_Timing_Driven'] is True and
            cfg['Verilog_Standard'] == 'Vlg_Std_Sysv2017', 'Review Gowin GUI profile')
    tcl = (BOARD/'build_primer25k.tcl').read_text(encoding='utf8').splitlines()
    for token in ('set gprj [open '+BASE+'.gprj r]', 'set_device -name $dev $pn', '        add_file $src', 'set_option -output_base_name '+BASE,
                  'set_option -top_module e203_primer25k_top', 'set_option -use_cpu_as_gpio 1',
                  'set_option -timing_driven 1', 'set_option -verilog_std sysv2017'):
        require(tcl.count(token) == 1, 'Review Gowin TCL option '+token)


def check_sdc():
    lines = [x.strip() for x in (BOARD/'primer25k.sdc').read_text(encoding='utf8').splitlines()
             if x.strip() and not x.strip().startswith('#')]
    path = 'u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/'
    # Apply only to first-stage D. The following synchronizer stages stay timed.
    for src, dst, maximum in [('motor100','u_adc_sync/u_evt',10), ('motor100','u_adc_sync/u_fault',10),
                              ('sys20','u_adc_sync/u_beat',10), ('motor100','u_drive_sync',50)]:
        for mode, ns in [('max',maximum), ('min',0)]:
            token = (f'set_{mode}_delay -from [get_clocks {{{src}}}] '
                     f'-to [get_pins {{{path}{dst}/meta_q_s*/D}}] {ns:.3f}')
            require(lines.count(token) == 1, 'Missing or duplicated CDC budget '+token)
    for mode, ns in [('max',30), ('min',0)]:
        for endpoints in ('[get_ports {adc_din_i*}] -to [get_clocks {sys20}]',
                          '[get_clocks {sys20}] -to [get_ports {adc_nsel_o adc_sck_o}]'):
            token = f'set_{mode}_delay -from {endpoints} {ns:.3f}'
            require(lines.count(token) == 1, 'Missing or duplicated ADC pad budget '+token)
    require(sum('u_drive_sync/' in x for x in lines)==2 and sum('adc_' in x for x in lines)==10,
            'Review ADC or drive constraints')
    require(sorted(x for x in lines if x.startswith('set_false_path')) ==
            ['set_false_path -from [get_ports {reset_btn uart_rx}]',
             'set_false_path -to [get_ports {uart_tx}]'], 'Review false path scope')


def check_drive(regs, icb, app):
    # Static profile assertions complement, but cannot replace, the circuit
    # and firmware tests. Preserve the dry-run and physical START distinction.
    def expect(text, *snippets):
        compact = ''.join(text.split())
        for token in snippets:
            require(''.join(token.split()) in compact, 'Review drive interlock: '+token)

    expect(app, '(g >> 20) == 0xa21u', 'BLDC(GUARD_CTRL) = drive ? G_DRIVE_START : G_DRY_START;')
    expect(regs,
           "CMD: bad = icb_cmd_read_i || (icb_cmd_wmask_i[0] && (wd >= 32'd6 || wd == 0));",
           "wire dry_start = guard_write && wd==32'd2;",
           "wire drive_start = guard_write && wd==32'd4;",
           'wire guard_eligible = guard_idle && adc_clean && adc_synced_i && !sync_error_q;',
           'guarded_start && (!guard_armed || !guard_eligible || start_used_q || test_stat[0])',
           'drive_start && !drive_cfg_ok',
           'wire drive_cfg_ok = applied_ok && initial_profile_q && cfg_result == 0;',
           "initial_profile_q <= drive_profile && u == 17'd120 && v == 17'd120 && w == 17'd120;",
           "wire drive_profile = rate_k == 13'd3750 && mode == 19'd100 && hall_cfg == 24'h7e0004;",
           "wire drive_commit_ok = drive_profile && u == v && v == w && u <= 17'd1500;",
           'drive_request_q && !drive_commit_ok',
           "cmd_arg_o <= guarded_start ? {24'b0,drive_start} : argument[24:0];",
           'if (stop_done) begin guard_armed <= 0; start_used_q <= 0; drive_request_q <= 0; end',
           "wire control_expired = drive_request_q && control_age_q == 19'd499999;",
           '.error_i(adc_err || sync_error || !rst_bus_link_ni || !link_up_i || inject_error || control_expired)',
           'wire pad_locked = !(drive_request_q && drive_sync_i && guard_armed && '
           '!adc_trip_o && !stopping && link_up_i && rst_bus_link_ni);')
    expect(icb, '.CMD_PRECHECKED(1)', '.drive_mode_o(drive_mode)', '.drive_permit_o(drive_permit)',
           'assign drive_permit_o = drive_permit && !s_stop_req && rst_b_n;',
           'bldc_cdc_sync u_drive_sync (.clk_i(clk_bus_i), .rst_ni(rst_b_n), '
           '.async_i(drive_mode), .sync_o(drive_sync))', '.drive_sync_i(drive_sync)')
    expect(logic('rtl/bldc/bldc_core.sv'),
           'if (!rst_n) drive_mode_o <= 0; else if (stop_req_i || trip) drive_mode_o <= 0; '
           'else if (start_pwm) drive_mode_o <= (CMD_PRECHECKED != 0) && cmd_arg_i[0]; '
           'else if (!running) drive_mode_o <= 0;',
           'assign drive_permit_o = drive_mode_o && fast_permit && safe_async_ni;',
           'wire permit = reset_n && !(|fault_q) && phase_valid_q && code_valid;',
           "assign hi_on_o = permit ? drive_hi : 3'b0;",
           "assign lo_on_o = permit ? drive_lo : 3'b0;")
    for name in ('soc_demo','soc_top','subsys_top','subsys_main','subsys_perips'):
        expect(logic('rtl/core/e203_'+name+'.v'), '.drive_permit_o(drive_permit_o)')


def check():
    subprocess.run([sys.executable, '-B', str(ROOT/'tools/prepare_primer25k.py'), '--check'], check=True)
    sources = rtl_sources()
    check_metadata()
    check_sdc()
    top = logic('board19/e203_primer25k_top.v')
    require(all(token in top for token in (
        'output wire [2:0] hin_pad, lin_pad,',
        'localparam integer MOTOR_OUTPUT_ENABLE = 1;',
        '.MOTOR_OUTPUT_ENABLE(MOTOR_OUTPUT_ENABLE)', '.DIAGNOSTIC(0), .H_ACTIVE(1), .L_ACTIVE(1)',
        '.s2_i(break_btn | reset_btn)', '.break_async_i(break_btn)',
        '.hi_on_o(hi_on), .lo_on_o(lo_on)', '.hi_on_i(hi_on), .lo_on_i(lo_on)',
        '.drive_permit_o(drive_permit)', '.pad_oe_o(adapter_oe)',
        'assign pad_oe = drive_permit && adapter_oe && !break_btn && !reset_btn;',
        ".hin_o(hin_data), .lin_o(lin_data)")), 'Output profile changed')
    adapter = logic('rtl/boards/primer25k/bldc_board_io.sv')
    require(all(token in adapter for token in (
        'wire inhibit = break_async_o | (|(hi_on_i & lo_on_i));',
        "wire [2:0] hi = inhibit ? 3'b000 : hi_on_i;",
        "wire [2:0] lo = inhibit ? 3'b000 : lo_on_i;",
        "assign hin_o = MOTOR ? (hi ^ {3{H_ACTIVE == 0}}) : 3'b000;",
        "assign lin_o = MOTOR ? (lo ^ {3{L_ACTIVE == 0}}) : 3'b000;",
        'assign pad_oe_o = MOTOR;')), 'Review pad shutdown and overlap interlock')
    pins = logic('board19/primer25k.cst')
    locs = re.findall(r'(?m)^IO_LOC "([^"]+)" (\w+);', pins)
    expect = {'clk50':'E2', 'reset_btn':'H11', 'break_btn':'H10', 'uart_tx':'C3', 'uart_rx':'B3',
              'adc_nsel_o':'F5', 'adc_sck_o':'A11'}
    for bus,balls in [('hin_pad','G10 G11 D10'),('lin_pad','D11 B10 B11'),
                      ('hall_pad_i','H5 H8 G7'),('adc_din_i','L5 K11 E11')]:
        expect.update({f'{bus}[{i}]': b for i,b in enumerate(balls.split())})
    require(len(locs)==19 and dict(locs)==expect, 'Check board19 pin locations')
    with (BOARD/'wiring.csv').open(encoding='utf-8-sig', newline='') as stream:
        dock = [r for r in list(csv.reader(stream))[1:] if r[16]]
    require(len(dock) == 14 and {r[16]:r[5] for r in dock} ==
            {k:v for k,v in expect.items() if k.startswith(('hin_pad','lin_pad','adc_','hall_'))},
            'Review 14 connector mappings')
    for pad in ('hin','lin'):
        require(re.findall(r'assign\s+' + pad + r'_pad\s*=\s*([^;]+);', top) ==
                [f"pad_oe ? {pad}_data : 3'b000"], 'Check guarded ' + pad)
        for bit in range(3):
            name = re.escape(f'{pad}_pad[{bit}]')
            require(re.search(r'IO_PORT "' + name + r'" IO_TYPE=LVCMOS33 PULL_MODE=NONE DRIVE=4;', pins), 'Pin settings: ' + name)
    perips = logic('rtl/core/e203_subsys_perips.v')
    ctrl = logic('firmware/base/src/motor_control.h')
    app = logic('firmware/base/src/main.c')
    require('bldc_icb #(.MIN_DEAD_TICKS(100), .SYNC_LINK_SAFETY(1)) u_bldc (' in perips and
            'BLDC(MODE) = MC_DEAD_TICKS;' in app and
            re.search(r'\bMC_DEAD_TICKS\s*=\s*100\b',ctrl), 'Expected 100-tick dead time in IP and firmware')
    require('MC_INITIAL = 120,' in ctrl and 'MC_START_LIMIT = 375,' in ctrl and
            'MC_LIMIT = 1500,' in ctrl, 'Review duty limits')
    require(chr(96)+'define E203_LOAD_PROGRAM' in logic('rtl/core/config.v'), 'ITCM init missing')
    require('$readmemh("../firmware/base/build/ram.hex", mem_r)' in
            logic('rtl/core/e203_itcm_ram.v'), 'ITCM path changed')
    fw = ROOT/'firmware/base/build'
    binary = (fw/'e203_bldc_soc.bin').read_bytes()
    require(all(x in binary for x in (b'FW=J-DRIVE-2.1-TUNE BOARD=19 PWM=GUARDED PP=', b' CAL=NO DT=', b'HALL=', b'KI_TS_Q8=', b'OK START', b'ERR START', b'UNIT=COUNTS', b'ADCSTAT')), 'Unexpected firmware profile')
    require(b'MA_NOM(U,V,W)=' in binary and b'PEAK_MA_NOM=' in binary, 'Missing nominal conversion')
    regs=logic('rtl/bldc/bldc_regs.sv')
    require(regs.count('bldc_adc_guard #(.HOLD_COUNTS(160), .REDUCE_COUNTS(240), .TRIP_COUNTS(600)) u_guard (')==2,
            'Review threshold equivalence in the main guard and private replay')
    require(".locked_i(!guard_armed)" in regs and 'GUARD_CTRL=120, GUARD_STAT=124' in regs and
            "12'ha21" in regs.lower() and
            all(tag in binary for tag in (b'GUARDSTAT',b'DRYRUN',b'DRYSTAT',b'TRIPTEST')) and
            'command(START,' not in app, 'Review ADC interlocks')
    require(all(tag in binary for tag in (b'HISTORY', b'TRACEPEAK', b'TRACEBAD', b' LIM=160,240,600')) and
            all(t in regs for t in ("T_TRIP=12'h080", "T_BAD=12'h094", "T_MAX=12'h0a8",
                                      "if (adc_trip_o && !trace_trip_q[15])")),
            'Review firmware trace support, register addresses or limit profile')
    require('.adc_din_i(adc_din_i)' in top and 'assign adc_' not in top, 'ADC path')
    icb=logic('rtl/bldc/bldc_icb.sv')
    require(all(x in binary for x in (b'LIMITSTAT',b'LIMIT1',b'LIMIT2',b'LIMITRESET',b'STARTPEAK',b'STARTLOG',b'LIMITLOG',b'STARTSTAT')), 'missing 2.1 diagnostics')
    require(all(x in regs for x in ("TUNE=12'h0e4", "wd[7:0] <= 8'd239", "wd[24:16] <= 9'd399", "tune_hold_q <= 8'd160", "tune_reduce_q <= 9'd240", 'tune_idle && tune_valid', 'startup_level', 'legacy_level')), 'startup limits')
    check_drive(regs, icb, app)
    require('bldc_adc_sync u_adc_sync' in icb and '.BLANK_FIRST(1)' in icb and
            'break_async_i | adc_trip | adc_motor_trip' in icb and
            '.SYNC_TRIGGER(1)' in regs and '.trigger_i(adc_launch_i)' in regs and
            b' SYNC=' in binary and b' SERR=' in binary, 'Review trigger, watchdog and ADC status')
    require(all(tag in binary for tag in (b'SELFTEST', b'TESTSTAT', b'TESTRESET', b'SIM_CCR=',
            b'ERR SELFTEST HW', b'ERR SELFTEST CTRL')), 'Missing private self-test firmware')
    require('TEST_CTRL=112, TEST_STAT=116' in regs and
            'bldc_adc_selftest u_selftest (' in regs and '.status_o(test_stat)' in regs and
            ".pad_locked_i(1'b1)" in regs and '.trip_o(adc_trip_o)' in regs and
            '.HOLD_COUNTS(160), .REDUCE_COUNTS(240), .TRIP_COUNTS(600)' in regs and
            'mc_step_limited(&shadow,' in app, 'Review synthetic guard and replay')
    print('BOARD CHECK PASS:', len(sources), 'RTL + CST/SDC, 19 pins, J-DRIVE-2.1-TUNE PWM GUARDED, idle 000/000, active-high HIN/LIN')
    print('ram.hex SHA256:', hashlib.sha256((fw/'ram.hex').read_bytes()).hexdigest())


if __name__ == '__main__':
    check()
