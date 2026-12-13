#!/usr/bin/env python3
"""Read-only file/link/evidence audit. Does not run RTL or change reports."""
from pathlib import Path
import hashlib
import json
import re
import sys
from urllib.parse import unquote

ROOT = Path(__file__).resolve().parents[1]
REPORTS = (
    "verification/pll_pwm/fault/summary.json",
    "verification/pll_pwm/vendor/summary.json",
    "verification/pll_pwm/timing/summary.json",
    "verification/core/sim/summary.json",
    "verification/core/timing/100/summary.json",
    "verification/core/timing/120/summary.json",
    "verification/pwm_fixed10k/summary.json",
    "verification/pwm_conflicts/summary.json",
    "verification/cdc/summary.json",
    "verification/timer/summary.json",
    "verification/timer/integration_summary.json",
    "verification/timer/synthesis/summary.json",
    "verification/timer/pnr/summary.json",
    "verification/timer/pnr/timing_summary.json",
    "verification/ubuntu/completion.json",
    "verification/ubuntu/timer/summary.json",
    "verification/ubuntu/timer/integration_summary.json",
    "verification/ubuntu/cdc/summary.json",
)


def main():
    errors = []
    checked = 0
    for relative in REPORTS:
        path = ROOT / relative
        try:
            report = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, ValueError) as exc:
            errors.append(f"{relative}: {exc}")
            continue
        if report.get("status") != "PASS":
            errors.append(f"{relative}: status={report.get('status')}")
        hashes = report.get("sha256", {})
        if not hashes:
            errors.append(f"{relative}: missing source hashes")
        for name, expected in hashes.items():
            # Older Windows CDC manifests used backslashes. Accept on Ubuntu too.
            source = (ROOT / name.replace("\\", "/")).resolve()
            if ROOT not in source.parents or not source.is_file():
                errors.append(f"{relative}: missing/out-of-project source {name}")
                continue
            if hashlib.sha256(source.read_bytes()).hexdigest() != expected:
                errors.append(f"{relative}: STALE source hash: {name}")
            checked += 1
        # Gowin report paths are relative to the synthesis summary directory.
        for name in report.get("reports", []):
            if not (path.parent / name).is_file():
                errors.append(f"{relative}: missing archived report {name}")
        for name, expected in report.get("evidence_sha256", {}).items():
            evidence = (path.parent / name).resolve()
            if ROOT not in evidence.parents or not evidence.is_file():
                errors.append(f"{relative}: missing evidence {name}")
            elif hashlib.sha256(evidence.read_bytes()).hexdigest() != expected:
                errors.append(f"{relative}: changed evidence {name}")
            checked += 1
        print(f"REPORT {relative}: recorded={report.get('status')}, hashes={len(hashes)}")

    documents = [ROOT / "README.md", *sorted((ROOT / "doc").glob("*.md")),
                 ROOT / "constraints/README.md", ROOT / "verification/README.md"]
    links = 0
    for path in documents:
        if not path.is_file():
            errors.append(f"missing document {path.relative_to(ROOT)}")
            continue
        text = path.read_text(encoding="utf-8")
        if text.count("```") % 2:
            errors.append(f"{path.name}: unbalanced code fence")
        for target in re.findall(r"\]\(([^\n]+?)\)", text):
            target = target.strip("<>")
            if re.match(r"(?:https?://|#)", target):
                continue
            links += 1
            destination = path.parent / unquote(target.split("#", 1)[0])
            if not destination.exists():
                errors.append(f"{path.name}: broken local link {target}")

    for problem in errors:
        print("FAIL: " + problem, file=sys.stderr)
    if errors:
        print("PROJECT AUDIT FAIL: restore missing files or rerun affected checks; do not rewrite stored hashes.")
        return 1
    print(f"PROJECT AUDIT PASS: {len(REPORTS)} reports, {checked} source-hash entries, "
          f"{len(documents)} documents, {links} local links. No simulation/synthesis was rerun.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
