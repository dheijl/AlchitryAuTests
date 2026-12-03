#!/bin/sh
# Simulate the whole design (sim/tb_top.sv + src/*.sv) with Vivado xsim.
# Run from anywhere: ./run_sim.sh (or ../sim.sh). Exits non-zero on errors.
# Set VIVADO_BIN if Vivado is not in ~/tools/Xilinx/Vivado/2024.1/bin.
set -e
cd "$(dirname "$0")"
B=${VIVADO_BIN:-$HOME/tools/Xilinx/Vivado/2024.1/bin}
S=../../src
mkdir -p work && cd work
# BUFIO, BUFR and IOBUF come from the unisims library (needs glbl)
$B/xvlog -sv ../tb_top.sv $S/*.sv
$B/xvlog "$B/../data/verilog/src/glbl.v"
$B/xelab -timescale 1ns/1ps -debug off -L unisims_ver tb glbl -s tb
# $error messages start with "Error:"; the last line is "done: N rounds, M errors"
out=$($B/xsim tb -R)
echo "$out" | grep -E 'Error|ERROR|round|done' || true
echo "$out" | grep -q 'done: .* 0 errors' || { echo "simulation FAILED" >&2; exit 1; }
