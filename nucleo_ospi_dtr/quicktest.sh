#!/bin/sh
#
# quick test to see if everything still works as before
#
./loop_test.py -n 10000 -i f10,s0,l8,q1,k1,y64,u1
./loop_test.py -n 1000000 -i f75,s0,l8,q1,k1,y70,u1,j17,i0:1,i5:2,i16:4,i6:8,i11:10,i8:20,i19:40,i7:80
./loop_test.py -n 1000000 -i f80,s0,l8,q1,k1,y66,u1,j17,i0:1,i5:2,i18:4,i6:8,i11:10,i8:a0,i21:40
./loop_test.py -n 1000000 -i f90,s0,l8,q1,k1,y63,u1,j15,i0:1,i4:2,i18:4,i5:8,i10:10,i8:a0,i22:40
