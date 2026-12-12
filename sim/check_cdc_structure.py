#!/usr/bin/env python3
"""Limited source/elaboration audit, NOT a vendor netlist CDC/MTBF tool."""
from pathlib import Path
import json
import re
import sys

ROOT = Path(__file__).resolve().parents[1]


def audit():
    sync = (ROOT / "rtl/bldc_cdc_sync.sv").read_text(encoding="utf-8")
    mailbox = (ROOT / "rtl/bldc_cdc_mailbox.sv").read_text(encoding="utf-8")
    top = (ROOT / "rtl/bldc_cdc.sv").read_text(encoding="utf-8")
    code = re.sub(r"//[^\n]*", "", sync)
    assert "meta_q <= async_i; sync_q <= meta_q;" in code
    assert "assign sync_o = sync_q;" in code
    # First stage's only RHS use is the second-stage input.
    assert len(re.findall(r"<=\s*meta_q\s*;", code)) == 1
    assert not re.search(r"assign\s+\w+\s*=\s*meta_q", code)
    assert "release_q <= release_meta_q;" in code
    assert "assign m_data_o = s_data_i;" in mailbox
    assert "s_result_o <= m_result_i;" in mailbox
    assert "reset_all_n = rst_bus_ni & rst_motor_ni & safe_async_ni" in top
    expected = {"u_cfg", "u_cmd", "u_snap"}
    found = set(re.findall(r"bldc_cdc_mailbox\s*#\(.*?\)\s+(u_\w+)\s*\(",top,re.S))
    assert found == expected, found
    instances = []
    for channel in sorted(expected):
        instances += [channel+"/u_req_sync", channel+"/u_ack_sync"]
    instances += ["u_motor_up", "u_bus_up", "u_stop_req", "u_stop_ack"]
    for name in instances[6:]:
        assert re.search(r"bldc_cdc_sync\s+"+name+r"\(",top)
    for name in ("u_req_sync", "u_ack_sync"):
        assert re.search(r"bldc_cdc_sync\s+"+name+r"\(",mailbox)
    # Review the actual elaborated module inventory produced by Icarus.
    vvp = (ROOT / "sim/build_cdc/cdc_dt12.vvp").read_text(encoding="utf-8")
    assert len(re.findall(r'\.scope module, "[^"]+" "bldc_cdc_sync"',vvp)) == 10
    assert len(re.findall(r'\.scope module, "[^"]+" "bldc_cdc_reset_sync"',vvp)) == 2
    constraints = (ROOT / "constraints/bldc_cdc_constraints.tcl").read_text(encoding="utf-8")
    commands = "\n".join(s for s in constraints.splitlines() if not s.lstrip().startswith("#"))
    assert "set_clock_groups" not in commands
    assert not re.search(r"set_false_path[^\n]*get_clocks",commands)
    assert "set_max_delay" in commands and "set_min_delay" in commands
    report = {"status": "PASS", "scope": "source guards and Icarus elaborated instance inventory",
              "single_bit_sync_instances": instances, "reset_sync_instances": 2,
              "manual_review": ["first stage only feeds second stage", "payload owners must hold until done",
                                "single-end reset escalates to both owners", "STOP does not share mailbox"],
              "pending": ["Gowin netlist fanout/primitive checks", "constraint binding", "post-route setup/hold and MTBF"]}
    (ROOT / "verification/cdc/structure.json").write_text(json.dumps(report,indent=2)+"\n",encoding="utf-8")
    print("STRUCTURE AUDIT PASS: 10 level synchronizers, 2 reset synchronizers; source/elaboration scope only")


if __name__ == "__main__":
    try:
        audit()
    except (AssertionError, FileNotFoundError) as exc:
        print(f"STRUCTURE AUDIT FAIL: {exc}",file=sys.stderr)
        sys.exit(1)
