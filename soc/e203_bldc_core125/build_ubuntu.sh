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
        exec python3 -B tools/check_results.py
        ;;
    check)    exec python3 -B tools/check_results.py ;;
    timing)   exec python3 -B tools/check_results.py --timing-only ;;
    *) echo "Usage: bash build_ubuntu.sh {rtl|firmware|cpu|soc|check|timing}" >&2; exit 2 ;;
esac
