#!/bin/sh
#
# quick test to see if everything still works as before, with MDMA (u3: the
# CPU stays off the bus during the data phase, no FIFO counters; u2 polls SR
# for the FIFO counters, which costs ~2 % CLK stalls at 90 MHz on 4 KB
# transfers: quicktest_u2.sh)
# settings: autocal_20261210_213241 (75/80, before the IO5 twist: to be
#   recalibrated), autocal_20261210_225251 (90, IO5 twisted with GND)
#   (README "Recommended settings per CLK rate")
#
./loop_test.py -n 10000 -i f10,l8,q1,k1,y64,u3,b2,x32,a2
./loop_test.py -n 1000000 -i f75,l8,q1,k1,y65,u3,b2,x32,a2,j12,i1:9,i0:2,i12:4,i7:10,i3:20,i14:40,i4:80
./loop_test.py -n 1000000 -i f80,l8,q1,k1,y59,u3,b2,x32,a2,j11,i1:9,i0:2,i12:4,i7:10,i3:20,i15:40,i4:80
./loop_test.py -n 1000000 -i f90,l8,q1,k1,y58,u3,b2,x32,a2,j10,i0:3,i13:4,i2:8,i15:10,i6:20,i16:40,i5:80
