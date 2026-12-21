#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
case "${1:-rtl}" in
    rtl)      exec python3 -B sim/run_checks.py ;;
    firmware) exec python3 -B tools/build_firmware.py ;;
    cpu)      exec python3 -B sim/run_checks.py --cpu-only ;;
    soc)
        python3 -B tools/build_firmware.py
        python3 -B sim/run_checks.py --soc
        exec python3 -B tools/check_results.py --soc-only
        ;;
    all)
        python3 -B tools/build_firmware.py
        python3 -B sim/run_checks.py --soc
        python3 -B sim/run_timing.py
        python3 -B boundary/run.py . --out verification/boundary_f
        python3 -B diagnostics/run_limits.py
        python3 -B diagnostics/run_slot.py
        python3 -B diagnostics/run_f.py
        python3 -B diagnostics/run_apply.py
        python3 -B diagnostics/run_hall_reload.py
        python3 -B diagnostics/run_board_reset.py
        python3 -B board19/compare.py --functional
        python3 -B diagnostics/run_mailbox.py
        python3 -B board19/run.py
        exec python3 -B tools/check_results.py
        ;;
    check)    exec python3 -B tools/check_results.py ;;
    timing)   exec python3 -B tools/check_results.py --timing-only ;;
    *) echo "Usage: bash build_ubuntu.sh {rtl|firmware|cpu|soc|all|check|timing}" >&2; exit 2 ;;
esac
