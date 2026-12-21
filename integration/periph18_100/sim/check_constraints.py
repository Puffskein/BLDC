#!/usr/bin/env python3
"""Tcl template tests with mock pin queries. Does NOT invoke Gowin or STA."""
from pathlib import Path
import json
import sys

ROOT = Path(__file__).resolve().parents[1]


def main():
    if not __debug__:
        raise RuntimeError('Do not use python -O with the constraint assertions')
    try:
        import tkinter
    except ImportError as exc:
        raise RuntimeError("Optional Tcl test requires tkinter; Ubuntu: sudo apt install python3-tk") from exc
    template = (ROOT / "constraints/bldc_cdc_constraints.tcl").read_text(encoding="utf-8")

    def setup():
        t = tkinter.Tcl()
        t.eval('''
            set calls {}
            proc get_pins {names} {
                if {[lsearch -exact $names MISSING] >= 0} { return {} }
                return $names
            }
            proc set_false_path {args} { global calls; lappend calls [linsert $args 0 false] }
            proc set_max_delay {args} { global calls; lappend calls [linsert $args 0 max] }
            proc set_min_delay {args} { global calls; lappend calls [linsert $args 0 min] }
            set BLDC_CDC_MAP_REVIEWED 1
            set bldc_sync_pairs {}
            for {set i 0} {$i < 11} {incr i} {
                lappend bldc_sync_pairs [list src${i}/Q sync${i}/meta_q/D]
            }
            set bldc_bundle_paths {}
            foreach name {cfg cmd cfg_result cmd_result snapshot} {
                lappend bldc_bundle_paths [list $name [list ${name}_src/Q] [list ${name}_dst/D] 10.0]
            }
        ''')
        return t

    t = setup()
    t.eval(template)
    assert t.eval('llength $calls') == '21'
    for tag, expected in [('false',11),('max',5),('min',5)]:
        count=t.eval('set n 0; foreach c $calls {if {[lindex $c 0] eq "'+tag+'"} {incr n}}; set n')
        assert int(count)==expected
    for setup_error, expected in [
        ('lset bldc_sync_pairs 1 [lindex $bldc_sync_pairs 0]','duplicate first stage'),
        ('lset bldc_bundle_paths 0 [lindex $bldc_bundle_paths 2]','duplicate bundle'),
        ('lset bldc_bundle_paths 0 3 11.0','invalid delay budget'),
        ('unset BLDC_CDC_MAP_REVIEWED','endpoint map'),
        ('set bldc_sync_pairs {}','11 sync pairs'),
        ('lset bldc_sync_pairs 0 [list MISSING dst/D]','missing/ambiguous'),
        ('lset bldc_bundle_paths 0 [list cfg [list MISSING] [list dst/D] 10.0]','incomplete bundle'),
    ]:
        t=setup(); t.eval(setup_error)
        try:
            t.eval(template)
        except tkinter.TclError as exc:
            assert expected in str(exc), str(exc)
        else:
            raise AssertionError('bad mapping unexpectedly accepted')
    result={"status":"PASS", "scope":"Tcl syntax and mock endpoint failure handling ONLY",
            "positive_cases":1,"negative_cases":7,"not_proven":"Gowin object mapping or timing"}
    (ROOT/'verification/cdc').mkdir(parents=True,exist_ok=True)
    (ROOT/'verification/cdc/constraints_template.json').write_text(json.dumps(result,indent=2)+'\n',encoding='utf-8')
    print('CONSTRAINT TEMPLATE PASS: syntax, 11 narrow exceptions, 5 max/min bundles, 7 rejection tests; not STA')


if __name__ == '__main__':
    try: main()
    except (AssertionError, RuntimeError) as exc:
        print(f'CONSTRAINT TEMPLATE FAIL: {exc}',file=sys.stderr)
        sys.exit(1)
