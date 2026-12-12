#!/usr/bin/env python3
"""Verify the original archive, unchanged lab source, and scoped CPU-base edits."""
from pathlib import Path
import hashlib
import json
import tarfile

ROOT = Path(__file__).resolve().parents[1]
WORKSPACE = ROOT.parents[1]


def digest(data):
    return hashlib.sha256(data).hexdigest()


def main():
    archive = ROOT / "archive/e203_wfi_original_20261212.tar.gz"
    manifest = json.loads((ROOT / "archive/e203_wfi_original_20261212.manifest.json").read_text(encoding="utf-8"))
    expected = manifest["files"]
    assert digest(archive.read_bytes()) == Path(str(archive) + ".sha256").read_text().split()[0]
    with tarfile.open(archive, "r:gz") as tar:
        found = {m.name.split("/", 1)[1]: digest(tar.extractfile(m).read())
                 for m in tar.getmembers() if m.isfile()}
    assert found == expected, "Archive content differs from the original manifest"
    original = WORKSPACE / manifest["source"]
    unchanged = None
    if original.is_dir():
        current = {p.relative_to(original).as_posix(): digest(p.read_bytes())
                   for p in original.rglob("*") if p.is_file()}
        unchanged = current == expected
        assert unchanged, "Original lab project was modified"
    destination = ROOT / "soc/e203"
    allowed_rtl = {"rtl/core/e203_soc_demo.v", "rtl/core/e203_soc_top.v",
                   "rtl/core/e203_subsys_top.v", "rtl/core/e203_subsys_main.v",
                   "rtl/core/e203_subsys_perips.v", "rtl/core/e203_itcm_ram.v",
                   "rtl/boards/primer25k/clk_unit.v", "rtl/boards/primer25k/e203_primer25k_top.v"}
    changes, removed, kept = [], [], []
    for name, old in expected.items():
        target = destination / name.replace("firmware/hello_world/", "firmware/base/")
        if not target.is_file():
            removed.append(name)
            if name.startswith("rtl/"):
                assert name == "rtl/core/led4_icb.sv", f"Unexpected removed RTL: {name}"
        elif digest(target.read_bytes()) != old:
            changes.append(name)
            if name.startswith("rtl/"):
                assert name in allowed_rtl, f"Unexpected CPU/RTL modification: {name}"
        else:
            kept.append(name)
    # The instruction set, TCM capacities and CPU execution RTL were not trimmed.
    assert "rtl/core/config.v" in kept
    for path in (destination / "rtl").rglob("*"):
        if path.is_file():
            text = path.read_text(encoding="utf-8", errors="replace")
            assert not any(token in text for token in ("led4_icb", "led_seg", "led_cc", "key_inc_n", "key_dec_n"))
    report = ROOT / "verification/soc_base"
    report.mkdir(parents=True, exist_ok=True)
    result = dict(status="PASS", date="2026-12-12", archive_files=len(expected),
                  archive_sha256=digest(archive.read_bytes()), original_source_unchanged=unchanged,
                  retained=len(kept), changed=changes, omitted_from_working_copy=removed,
                  note="Omitted source and old build/test artifacts remain recoverable from the original archive.")
    (report / "source_audit.json").write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    print(f"PASS: archive={len(expected)} files; original_unchanged={unchanged}; retained={len(kept)}; scoped_changes={len(changes)}")


if __name__ == "__main__":
    main()
