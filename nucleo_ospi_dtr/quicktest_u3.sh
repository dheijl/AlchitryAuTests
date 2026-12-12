#!/bin/sh
#
# quick test to see if everything still works as before, with MDMA (u3: the
# CPU stays off the bus during the data phase, no FIFO counters; u2 polls SR
# for the FIFO counters, which costs ~2 % CLK stalls at 90 MHz on 4 KB
# transfers: quicktest_u2.sh)
# settings (IO0, IO7 and IO5 twisted with GND): autocal_20261211_131848
#   (75/80), autocal_20261211_141142 (90)
#   (README "Recommended settings per CLK rate")
#
./loop_test.py -n 10000 -i f10,s0,l8,q1,k1,y64,u3,b2,x32,a2
./loop_test.py -n 1000000 -i f75,s0,l8,q1,k1,y67,u3,b2,x32,a2,j12,i0:3,i12:4,i1:8,i16:10,i5:20,i14:40,i4:80
./loop_test.py -n 1000000 -i f80,s0,l8,q1,k1,y60,u3,b2,x32,a2,j11,i1:9,i0:2,i12:4,i16:50,i4:a0
./loop_test.py -n 1000000 -i f90,s0,l8,q1,k1,y57,u3,b2,x32,a2,j10,i2:1,i0:2,i13:4,i1:8,i15:10,i5:20,i16:40,i6:80
./loop_test.py -n 1000000 -i f90,s0,l8,q1,k1,y57,u3,b2,x32,a2,j10,i2:1,i0:2,i13:4,i1:8,i15:10,i5:20,i16:40,i6:80

