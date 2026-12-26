#!/usr/bin/env bash
# Exercise teiram's scaler with the parameters selected by the Quadra project.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
for opt in SMALL_VBUF DISABLE_ADAPTIVE DOWNSCALE_NN; do
    grep -Fq "VERILOG_MACRO \"MISTER_${opt}=1\"" MacQuadra800_ch96.qsf
done
grep -Fq ".RAMBASE(32'h1E800000)" template/sys/sys_top.v
grep -FA1 '`ifdef MISTER_SMALL_VBUF' template/sys/sys_top.v | grep -Fq ".RAMSIZE(32'h00200000)"
ghdl synth --std=08 -frelaxed --latches --out=verilog \
    '-gRAMBASE=x"1E800000"' '-gRAMSIZE=x"00200000"' -gFRAC=8 -gN_DW=128 -gN_AW=28 \
    -gADAPTIVE=false -gDOWNSCALE_NN=true -gPALETTE2=false \
    template/sys/ascal.vhd -e ascal > "$work/ascal.v"
verilator --cc --exe --build -j 1 --output-split 999999 --output-split-cfuncs 999999 \
    --top-module ascal --Mdir "$work/obj" -Wno-fatal -Wno-WIDTH \
    "$work/ascal.v" "$PWD/sim/ch96/scaler.cpp"
"$work/obj/Vascal"
