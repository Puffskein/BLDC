#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
case "${1:-rtl}" in
    rtl) exec python3 sim/run_checks.py ;;
    firmware) exec python3 tools/build_firmware.py ;;
    soc)
        python3 tools/build_firmware.py
        exec python3 sim/run_checks.py --soc
        ;;
    *) echo "Usage: bash build_ubuntu.sh {rtl|firmware|soc}" >&2; exit 2 ;;
esac
