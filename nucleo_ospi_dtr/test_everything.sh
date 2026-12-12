#!/bin/bash
#
# Short test of everything, DTR and SDR, at the highest rate each supports
# with margin (settings: quicktest_u3.sh / quicktest_sdr_rates.sh, README
# "Recommended settings per CLK rate"):
#   DTR  90 MHz, 8 lines, DQS         (autocal_20261211_141142)
#   SDR 140 MHz, 8 lines, sample shift (autocal_20261211_171304)
#
# Per mode:
#   1. loopback, 256-byte transfers, the recommended settings
#   2. loopback, 4096-byte transfers
#   3. PRBS reads (Au -> Nucleo) and PRBS writes (Nucleo -> Au, Au checks)
#   4. serial round trip (serial_test.py: Au serial port -> DRQ -> OCTOSPI
#      read and write -> echo), random lines, writes echo the read (e1)
#   5. quick calibration maps: read window (y) and per-line write windows,
#      to see the margin around the recommended y / taps. Fails only if
#      there is no clean window. Not followed by a test at the settings it
#      chose: without harvesting the write windows look wider than they
#      are (DTR 90 MHz: IO0 seems clean up to s21, autocal's harvesting
#      found it fails above s2), so its middle can sit on a real edge
#      (2026-12-12: IO0 at s2, 3 write errors in 1M). Only autocal.py
#      gives settings to rely on.
# Ends with DTR at 10 MHz (and e0), as the other quicktests leave it.
#
# Every step runs even if an earlier one failed; a summary follows, exit
# code 1 if anything failed. Takes a few minutes.
#
cd "$(dirname "$0")"

COMMON=u3,b2,x32,a2
DTR="f90,s0,l8,q1,k1,y57,$COMMON,j10,i2:1,i0:2,i13:4,i1:8,i15:10,i5:20,i16:40,i6:80"
SDR="f140,s2,q0,l8,k2,y103,$COMMON,j0,i13:89,i11:2,i15:54,i14:20"
BASE="f10,s0,l8,q1,k1,y64,$COMMON"

results=()
fails=0

run() {     # run <label> <command...>
    local label=$1; shift
    echo
    echo "=== $label: $*"
    if "$@"; then
        results+=("PASS  $label")
    else
        results+=("FAIL  $label")
        fails=$((fails + 1))
    fi
}

run "10 MHz DTR basics" ./loop_test.py -n 10000 -i "$BASE"

for mode in DTR SDR; do
    set=${!mode}
    run "$mode loop 256 B"       ./loop_test.py -n 1000000 -i "$set"
    run "$mode loop 4096 B"      ./loop_test.py -n 50000 --length 4096 -i "$set"
    run "$mode PRBS read"        ./loop_test.py -n 1000000 --mode read  -i "$set"
    run "$mode PRBS write"       ./loop_test.py -n 1000000 --mode write -i "$set"
    run "$mode serial round trip" ./serial_test.py -n 300 --random --length 196 -i "$set,e1"
    run "$mode calibration maps" ./loop_test.py -i "$set" --calibrate 1000 --wcalibrate 1000 --cal-only
done

run "back to 10 MHz DTR" ./loop_test.py -n 10000 -i "$BASE,e0"

echo
echo "=== summary"
printf '%s\n' "${results[@]}"
if [ $fails -eq 0 ]; then
    echo "all ${#results[@]} steps passed"
else
    echo "$fails of ${#results[@]} steps FAILED"
    exit 1
fi
