#!/bin/sh
# Run the top-level testbench (sim/tb_top.sv) with Vivado xsim.
# Exits non-zero if the testbench reports errors. See sim/run_sim.sh.
set -e
exec "$(dirname "$0")/sim/run_sim.sh"
