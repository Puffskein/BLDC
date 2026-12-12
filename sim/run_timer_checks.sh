#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
python3 sim/run_timer_checks.py
python3 sim/run_timer_cdc_checks.py
