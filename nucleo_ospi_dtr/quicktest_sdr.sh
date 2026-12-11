#!/bin/sh
#
# SDR bring-up (needs the Au bitstream of 2026-12-11 or later and
# Nucleo_OSPI_DTR with s<n>): 10 MHz, every width, loopback, PRBS reads and
# PRBS writes, without (s1) and with (s2) the OCTOSPI's sample shift.
# Not calibrated: y64 as for DTR at 10 MHz, the Au's taps as they are.
# Higher rates: autocal.py --data sdr (or sdr-shift) first.
#
for s in 1 2; do
    for l in 1 4 8; do
        ./loop_test.py -n 10000 -i f10,s$s,l$l,q0,k1,y64,u3,b2,x32,a2
        ./loop_test.py -n 10000 --mode read
        ./loop_test.py -n 10000 --mode write
    done
done
# back to DTR, 8 lines (the Nucleo keeps its settings)
./loop_test.py -n 10000 -i f10,s0,l8,q1,k1,y64,u3,b2,x32,a2
