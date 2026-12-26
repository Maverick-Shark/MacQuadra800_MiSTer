#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# With PS2DIV=0 the generate block is disabled. Verilator still resolves
# references to its signals in constant-false procedural branches.
sed '/wire        io_strobe=/i\
reg kbd_we, kbd_rd, mouse_we, mouse_rd;\
reg [7:0] kbd_data, mouse_data;\
wire [8:0] kbd_data_host, mouse_data_host;' template/sys/hps_io.sv > "$work/hps_io.sv"
printf '\x60define BUILD_DATE "000000"\n' > "$work/build_id.v"
mapfile -t defs < <(awk '$3=="VERILOG_MACRO" {gsub(/"/,"",$4); print "-D"$4}' MacQuadra800_ch96.qsf)
mapfile -t sources < <(awk '$3~/^(SYSTEM)?VERILOG_FILE$/ && $4 !~ /sdram|pll_video/ {print $4}' files.qip)
verilator --cc --exe --build -j 1 --output-split 999999 --output-split-cfuncs 999999 \
    --top-module boot --Mdir "$work/obj" -Wno-fatal -Wno-BLKANDNBLK \
    -Wno-PROCASSWIRE -Wno-PINMISSING -Wno-WIDTH -Wno-TIMESCALEMOD \
    -I"$work" -I"$PWD" -DSIMULATION -Irtl -Irtl/ap68040/rtl "${defs[@]}" \
    sim/ch96/boot.sv "${sources[@]}" rtl/ap68040/rtl/*.v \
    "$work/hps_io.sv" template/sys/{math,video_freak}.sv "$PWD/sim/ch96/boot.cpp"
"$work/obj/Vboot"
