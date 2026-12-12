#!/bin/bash
#
# Burn-in: test_everything.sh at full length, at every rate that has
# recommended (autocal) settings, README "Recommended settings per CLK rate":
#   dtr75 dtr80   autocal_20261211_131848   (= quicktest_u3.sh)
#   dtr90         autocal_20261211_141142
#   sdr100        autocal_20261211_160100   (= quicktest_sdr_rates.sh)
#   sdr120        autocal_20261211_165546   (calibrated with reduced counts)
#   sdr140        autocal_20261211_171304
#
# Per rate, with autocal's verification counts:
#   1. loopback, 256-byte transfers         20,000,000
#   2. loopback, 4096-byte transfers         1,250,000 (the same bytes)
#   3. PRBS reads / PRBS writes              5,000,000 each
#   4. serial round trip, random lines, e1         300 lines (checks the
#      normal read / write opcodes and the system side, not bus margin)
#   5. calibration maps at autocal's counts (--calibrate 5000,
#      --wcalibrate 10000), margin picture only (see test_everything.sh)
# About 10-12 minutes per rate, ~1 hour for all six.
#
# Usage:
#   ./test_everything_full.sh                 # all rates
#   ./test_everything_full.sh dtr90 sdr140    # only these
# Output also goes to burnin_<date>_<time>.log. Every step runs even if an
# earlier one failed; summary at the end, exit code 1 if anything failed.
# Ends with DTR at 10 MHz (and e0), as the quicktests leave it.
#
cd "$(dirname "$0")"

COMMON=u3,b2,x32,a2
declare -A SET=(
    [dtr75]="f75,s0,l8,q1,k1,y67,$COMMON,j12,i0:3,i12:4,i1:8,i16:10,i5:20,i14:40,i4:80"
    [dtr80]="f80,s0,l8,q1,k1,y60,$COMMON,j11,i1:9,i0:2,i12:4,i16:50,i4:a0"
    [dtr90]="f90,s0,l8,q1,k1,y57,$COMMON,j10,i2:1,i0:2,i13:4,i1:8,i15:10,i5:20,i16:40,i6:80"
    [sdr100]="f100,s2,q0,l8,k2,y68,$COMMON,j0,i15"
    [sdr120]="f120,s2,q0,l8,k2,y92,$COMMON,j0,i15"
    [sdr140]="f140,s2,q0,l8,k2,y103,$COMMON,j0,i13:89,i11:2,i15:54,i14:20"
)
ORDER=(dtr75 dtr80 dtr90 sdr100 sdr120 sdr140)
BASE="f10,s0,l8,q1,k1,y64,$COMMON"

rates=("$@")
[ ${#rates[@]} -eq 0 ] && rates=("${ORDER[@]}")
for r in "${rates[@]}"; do
    [ -n "${SET[$r]}" ] || { echo "unknown rate '$r'; known: ${ORDER[*]}" >&2; exit 2; }
done

LOG=burnin_$(date +%Y%m%d_%H%M%S).log
exec > >(tee "$LOG") 2>&1
echo "burn-in $(date '+%F %T'), rates: ${rates[*]}, log: $LOG"

results=()
fails=0

run() {     # run <label> <command...>
    local label=$1; shift
    local t0=$SECONDS
    echo
    echo "=== $(date +%T) $label: $*"
    if "$@"; then
        results+=("PASS  $label ($((SECONDS - t0)) s)")
    else
        results+=("FAIL  $label ($((SECONDS - t0)) s)")
        fails=$((fails + 1))
    fi
}

run "10 MHz DTR basics" ./loop_test.py -n 10000 -i "$BASE"

for r in "${rates[@]}"; do
    set=${SET[$r]}
    run "$r loop 256 B"        ./loop_test.py -n 20000000 -i "$set"
    run "$r loop 4096 B"       ./loop_test.py -n 1250000 --length 4096 -i "$set"
    run "$r PRBS read"         ./loop_test.py -n 5000000 --mode read  -i "$set"
    run "$r PRBS write"        ./loop_test.py -n 5000000 --mode write -i "$set"
    run "$r serial round trip" ./serial_test.py -n 300 --random --length 196 -i "$set,e1"
    run "$r calibration maps"  ./loop_test.py -i "$set" --calibrate 5000 --wcalibrate 10000 --cal-only
done

run "back to 10 MHz DTR" ./loop_test.py -n 10000 -i "$BASE,e0"

echo
echo "=== summary ($(date '+%F %T'), $((SECONDS / 60)) min)"
printf '%s\n' "${results[@]}"
if [ $fails -eq 0 ]; then
    echo "all ${#results[@]} steps passed"
else
    echo "$fails of ${#results[@]} steps FAILED"
    exit 1
fi
