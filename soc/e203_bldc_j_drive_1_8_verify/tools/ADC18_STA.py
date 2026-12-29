#!/usr/bin/env python3
"""Print a compact excerpt from Gowin tr_content HTML. No project imports or writes."""
import html
import re
import sys
from pathlib import Path

default = "board19/impl/pnr/e203_bldc_drive_1_8_verify_tr_content.html"
file = Path(sys.argv[1] if len(sys.argv) > 1 else default)
if not file.is_file():
    sys.exit("Report not found. Run in the project root containing board19, or pass the HTML path: " + str(file))
doc = file.read_text(encoding="utf-8", errors="replace")


def section(name):
    at = doc.find('name="' + name + '"')
    if at == -1:
        return ""
    end = doc.find('name="', at + 6)
    return doc[at:end if end >= 0 else None]


def rows(block):
    for tr in re.findall(r"<tr\b[^>]*>(.*?)</tr>", block, re.I | re.S):
        cells = re.findall(r"<td\b[^>]*>(.*?)</td>", tr, re.I | re.S)
        if cells:
            yield [html.unescape(re.sub(r"<[^>]*>", "", x)).strip() for x in cells]


def short(s):
    return s.split("/u_bldc/")[-1].replace("u_core/", "").split("u_e203_subsys_main/")[-1]


def summary(block):
    return {r[0]: r[1] for r in rows(block) if len(r) == 2}


sta = summary(section("STA_Tool_Run_Summary"))
if not sta:
    sys.exit("STA summary missing. Select the Gowin *_tr_content.html file.")
print("=== STA", file.name, "(ns) ===")
for kind in ["Setup", "Hold"]:
    print(kind, "violating endpoints", sta.get("Numbers of " + kind + " Violated Endpoints", "?"))
for r in rows(section("Max_Frequency_Report")):
    if len(r) >= 4 and r[1] in ("motor100", "sys20"):
        print(r[1], "target", r[2], "Fmax", r[3])
for r in rows(section("Total_Negative_Slack_Report")):
    if len(r) >= 4 and r[3] != "0":
        print(*r[:2], "TNS", r[2], "endpoints", r[3])

setup = list(rows(section("Setup_Slack_Table1")))
for label, tab in [("Setup", setup), ("Hold", list(rows(section("Hold_Slack_Table")))),
                   ("Recovery", list(rows(section("Recovery_Slack_Table")))),
                   ("Removal", list(rows(section("Removal_Slack_Table")))),
                   ("PulseWidth", list(rows(section("MIN_PULSE_WIDTH_TABLE"))))]:
    data = [r for r in tab if len(r) >= 4 and r[0].isdigit()]
    if not data:
        print(label, "NO TABLE DATA")
        continue
    worst = min(data, key=lambda r: float(r[1]))
    print(label, "min", worst[1], "path", worst[0])
    bad = [r for r in data if float(r[1]) < 0]
    for r in bad[:24]:
        print("  #" + r[0], r[1], short(r[2]), "->", short(r[3]) if label != "PulseWidth" else short(r[-1]))
    if len(bad) > 24:
        print("  ... omitted", len(bad) - 24)

def show_details(label, anchor, tab, limit):
    details = section(anchor)
    parts = re.split(r"<h3[^>]*>\s*Path\s*(\d+)\s*</h3>", details, flags=re.I)
    paths = dict(zip(parts[1::2], parts[2::2]))
    if not paths:
        print(label, "analysis details missing")
    seen = set()
    for r in tab:
        if len(r) < 6 or not r[0].isdigit():
            continue
        if float(r[1]) >= 0 and seen:
            continue
        group = (r[2], re.sub(r"_\d+_s\d+/", "/", r[3]))
        if group in seen or len(seen) >= limit:
            continue
        block = paths.get(r[0], "")
        if not block:
            continue
        seen.add(group)
        stats = summary(block)
        print(label + " #" + r[0], r[1], r[4], "->", r[5], short(r[2]), "->", short(r[3]))
        print("  levels", stats.get("Logic Level"), "skew", stats.get("Clock Skew"), stats.get("Arrival Data Path Delay"))
        print("  AT  route  cell  fanout  node")
        route = "-"
        for line in rows(block.split("Data Required Path")[0]):
            if len(line) != 7:
                continue
            at, delay, typ, edge, fanout, loc, node = line
            if typ == "tNET":
                route = delay
                if node.endswith(("/D", "/CE", "/CLEAR", "/PRESET", "/RESET", "/SET")):
                    print(" ", at, delay, "-", fanout, short(node))
            elif typ in ("tC2Q", "tINS"):
                print(" ", at, "-" if typ == "tC2Q" else route, delay, fanout, short(node))
                route = "-"

show_details("Setup", "Setup_Analysis1", setup, 3)
show_details("Recovery", "Recovery_Analysis", list(rows(section("Recovery_Slack_Table"))), 2)
for kind in ("Hold", "Removal"):
    tab = list(rows(section(kind + "_Slack_Table")))
    if any(len(r) >= 4 and r[0].isdigit() and float(r[1]) < 0 for r in tab):
        show_details(kind, kind + "_Analysis", tab, 2)

adc = [r for r in rows(section("SDC_Report")) if len(r) >= 3 and "adc_" in r[2].lower()]
print("ADC SDC rows", len(adc), "(J-DRIVE-1.8 expects 4 pad and 6 CDC rows)")
for r in adc:
    print(" ", r[1], r[2])
permit = [r for r in rows(section("SDC_Report")) if len(r) >= 3 and "u_drive_sync/" in r[2]]
print("Drive permit CDC SDC rows", len(permit), "(J-DRIVE-1.8 expects 2)")
for r in permit:
    print(" ", r[1], r[2])
for mode in ("Setup", "Hold"):
    blocks = section(mode + "_Analysis_Exceptions").split("Timing Path Constraint[")[1:]
    drive_groups = groups = 0
    for b in blocks:
        head = html.unescape(b.split("</h4>")[0])
        if "u_drive_sync/" in head:
            drive_groups += 1
            vals = [float(t[1]) for t in rows(b) if len(t) == 2 and t[0] == "Slack"]
            print("Drive permit CDC", mode, "group", head.split("]")[0], "min shown",
                  min(vals) if vals else "NO SLACK", "target u_drive_sync/meta_q")
        if "adc_" not in head.lower():
            continue
        groups += 1
        vals = [float(t[1]) for t in rows(b) if len(t) == 2 and t[0] == "Slack"]
        pads = sorted(set(re.findall(r"adc_(?:din_i(?:\[\d+\]|_\d+)?|nsel_o|sck_o)", b.split("</h4>")[-1])))
        dest = re.search(r"u_adc_sync/(u_evt|u_fault|u_beat)", head)
        if dest:
            pads = [dest.group(0) + "/meta_q"]
        print("ADC", mode, "group", head.split("]")[0], "min shown", min(vals) if vals else "NO SLACK", "nodes shown", *pads)
    if drive_groups != 1:
        print("Drive permit CDC", mode, "groups shown", drive_groups, "(expected 1)")
    if groups != 5:
        print("ADC", mode, "groups shown", groups, "(expected 5: 2 pad + 3 CDC)")
print("=== END STA ===")
