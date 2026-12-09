#!/bin/sh
#
# quick test to see if everything still works as before, with MDMA (u3: the
# CPU stays off the bus during the data phase, no FIFO counters; u2 polls SR
# for the FIFO counters, which costs ~2 % CLK stalls at 90 MHz on 4 KB
# transfers: quicktest_u2.sh)
# settings: autocal_20261209_182555 (README "Recommended settings per CLK rate")
#
./loop_test.py -n 10000 -i f10,l8,q1,k1,y64,u3,b2,x32,a2
./loop_test.py -n 1000000 -i f75,l8,q1,k1,y69,u3,b2,x32,a2,j17,i0:1,i4:2,i17:4,i5:8,i10:10,i8:20,i19:40,i7:80
./loop_test.py -n 1000000 -i f80,l8,q1,k1,y62,u3,b2,x32,a2,j16,i0:1,i4:a,i17:4,i10:10,i7:a0,i21:40
./loop_test.py -n 1000000 -i f90,l8,q1,k1,y60,u3,b2,x32,a2,j15,i0:1,i4:2,i17:4,i3:8,i10:10,i8:20,i22:40,i7:80
