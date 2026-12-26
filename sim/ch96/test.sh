#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
iverilog -g2012 -s tb_ddr -o "$work/ddr" sim/ch96/tb_ddr.sv rtl/ch96/quadra_ddr.sv
vvp "$work/ddr"
iverilog -g2012 -s tb_wombat_store_buffer -o "$work/store" \
    verilator/tb_wombat_store_buffer.sv rtl/wombat_store_buffer.sv
vvp "$work/store"
