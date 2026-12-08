#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
O=$(realpath -m "${1:-build/rvv}")
rm -rf "$O"
mkdir -p "$O"
verilator --binary --assert -Wall -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNDRIVEN -Mdir "$O/obj" --top-module rvv_tb rtl/to2610_rvv.sv htest/rvv_tb.sv
"$O/obj/Vrvv_tb" | tee "$O/rvv.log"
grep -q '^PASS to2610-rvv:' "$O/rvv.log"
