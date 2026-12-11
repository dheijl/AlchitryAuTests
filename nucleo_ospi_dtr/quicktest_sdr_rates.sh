#!/bin/sh
#
# quick check of SDR data with the sample shift (s2) at the recommended
# settings (README "Recommended settings per CLK rate", SDR part; current
# wiring, 2026-12-11): 100 MHz (autocal_20261211_160100), 120 MHz
# (autocal_20261211_165546, reduced counts), 140 MHz (autocal_20261211_171304),
# then back to DTR (the Nucleo keeps s<n>)
#
./loop_test.py -n 10000 -i f10,s2,q0,l8,k1,y64,u3,b2,x32,a2
./loop_test.py -n 1000000 -i f100,s2,q0,l8,k2,y68,u3,b2,x32,a2,j0,i15
./loop_test.py -n 1000000 -i f120,s2,q0,l8,k2,y92,u3,b2,x32,a2,j0,i15
./loop_test.py -n 1000000 -i f140,s2,q0,l8,k2,y103,u3,b2,x32,a2,j0,i13:89,i11:2,i15:54,i14:20
./loop_test.py -n 1000000 --mode write
./loop_test.py -n 10000 -i f10,s0,l8,q1,k1,y64,u3,b2,x32,a2
