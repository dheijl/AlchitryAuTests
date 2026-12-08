#!/usr/bin/env python3
"""Loopback test: the Nucleo writes pseudo-random data to the Au and reads it back.

The Nucleo (Nucleo_OSPI_DTR, command r<n>) does the whole test on its own: per
transfer it writes n bytes with a loop write (the Au stores them, no serial
echo, no DRQ), reads them back with a loop read and compares. Only errors, a
progress line per second and a summary come back over the ST-LINK virtual
COM port, so the test runs at bus speed instead of serial port speed. This
script sets the Nucleo up, starts the run and shows what comes back. The Au's
serial port is not used.

On a mismatch the Nucleo reads the data a second time to tell where it went
wrong:
  READ   the second read was right: the first read was wrong
  WRITE  both reads returned the same wrong data: the Au stored it wrong,
         or a read error that repeats exactly (the second read sends the
         same bytes). The latter is common: at SDR 100 MHz y20/y40 most
         "WRITE" errors went away with a larger y, which only moves reads.
  READ2  both reads wrong, differently
  XFER   the OCTOSPI transfer itself failed (HAL error, e.g. a timeout)
Each error line says how many bytes were wrong, the first one, and which
bits were wrong in any byte, translated to IO lines for 4 and 8 lines.

--mode read / --mode write test one direction only, with PRBS data from a
seed per transfer that goes to the Au in the address phase (both sides
generate the data, see the README, "PRBS"):
  read   the Au sends, the Nucleo compares. Errors: READ, or SEED when the
         Au's status shows it got another seed.
  write  the Nucleo sends, the Au compares and the Nucleo reads its status.
         Errors: WRITE, SEED (the Au checked another seed), STATUS (no two
         status reads agreed: result unknown).

--calibrate first sweeps the delay block (y1..y128 at the current k) with
PRBS reads, prints a map (. = clean, 1-9 = bad transfers, # = 10 or more)
and sets y to the middle of the longest clean run. Only reads depend on y.

--wcalibrate does the same for writes: it sweeps where the Au samples,
s = data tap - CLK tap from -31 to 31 (IDELAYs on the Au's IO inputs and
on its CLK input, 78 ps per tap, opcode 0xD0; larger s = earlier sample),
with PRBS writes, counting bad writes per IO line (a status read after
each write), and gives each line its own data tap and CLK the tap that put
every line in the middle of its own clean run (per-line deskew). It prints
a map for all lines and one per line, and the result as -i settings
(j<clk>,i<tap>:<mask>,...). The results come back
in status reads, so the reads must work: with both, --calibrate runs first.

Harvesting (README, the end of "PRBS tests and a continuously running
clock"): the rare failing transfers that random
data finds only once in millions at a good y fail far more often just
outside the clean window. --save FILE appends the transfers that fail in a
run (READ, READ2, WRITE in loop mode; READ in read / loopprbs mode) to
FILE, one per line (source, seed, length, transfer, kind, y); runs at both
edges can go into the same file. --hcalibrate N --harvest FILE [--harvest
FILE2 ...] sends them to the Nucleo (h<seed>:<i>, up to 512, duplicates
dropped) and calibrates y with N reads of each per y (ch<n>), the transfers
stored with loop writes as in --pcalibrate. --length comes from the file.
A file is only valid for the wiring, rate, length and j/i taps it was
harvested with (README, "Harvest files").

--auto does all of it: a PRBS sweep (--calibrate N, default 5000 reads per
y) gives a window; random loop transfers at the y just outside each edge
(up to --auto-xfers, stepping up to 3 y further out in round 1 if nothing
fails) are harvested, up to 100 per edge; a replay (200 reads each) gives
the harvested window, and its edges are harvested next, until a round
finds nothing new (at most 4 rounds). Then --auto-repeats replays with
--auto-reads reads each, and y is set to the middle of the longest run of
y values clean in the PRBS sweep and in every replay (the edges move a
little between runs). New transfers go to --save (default
harvest_<date>_<time>.txt); --harvest files (e.g. a known rare one) are
replayed with them and take places in the Nucleo's 512 first. --auto
never reads harvest files by itself: not the --save file, not any h*.txt;
only those named with --harvest. Each harvest run uses its own seed. With --wcalibrate
the write calibration runs first, with the y from -i.

Usage:
  ./loop_test.py -n 100000 -i f100,l8,q1,y64      # 100000 transfers of 256 bytes
  ./loop_test.py -n 0 -i f90,l8,q1,k1,y64         # until Ctrl-C
  ./loop_test.py -n 1000000 --length 196 --seed 7 -i f110,l8,q1,y52
  ./loop_test.py -n 10000 --dump -i f110,l8,q1,y40   # hex of each bad transfer
  ./loop_test.py -n 100000 --mode write -i f80,l8,q1,k1,y80
  ./loop_test.py --calibrate --cal-only -i f80,l8,q1,k1   # just find y
  ./loop_test.py --calibrate 5000 -n 1000000 --mode read -i f90,l8,q1,k1
  ./loop_test.py --calibrate --wcalibrate --cal-only -i f70,l8,q1,k1,u1
  ./loop_test.py --wcalibrate 2000 -n 100000 --mode write -i f70,l8,q1,k1,y77,u1
  ./loop_test.py -n 1000000 --max-errors 100 --save h80.txt -i f80,...,y68   # harvest
  ./loop_test.py --hcalibrate 100 --harvest h80.txt --cal-only -i f80,...
  ./loop_test.py --auto --harvest h_known.txt -n 20000000 -i f80,...   # calibrate, then verify

Things to know:
  - Needs the Au design with the loop opcodes (opcode + 0x10, see
    src/ospi_peripheral.sv) and Nucleo_OSPI_DTR with r<n>; --mode
    read/write and --calibrate need the PRBS opcodes and m<n>/c<n>;
    --wcalibrate (and i<n>, j<n> in -i) the input/CLK delay opcode and cw<n>.
  - -i takes the same settings as serial_test.py (f, l, q, d, y, k, w, u,
    i, j; e has no effect here). Without -i the Nucleo keeps its current settings.
  - --length must be even (2..256), as for the Nucleo's other DTR transfers.
  - Transfer i of a run gets the same data for the same --seed and
    --length, so a failing run can be repeated exactly.
  - The ST-LINK port must not be open in another program.
"""

import argparse
import re
import sys
import time

from serial_test import find_port, nucleo_init, parse_init

import serial

FIRMWARE = "Nucleo_OSPI_DTR"
LEN_EVEN = True             # DTR: the Nucleo takes even lengths only
MODES = {"loop": 0, "read": 1, "write": 2, "loopprbs": 3}  # m<n>


def io_lines(bits, width):
    """The IO lines that had wrong bits: 8 lines bit n = IOn, 4 lines the high
    nibble (first transfer) and the low nibble both on IO3..IO0. 1 line:
    IO0 carries writes, IO1 reads, which the error kind already tells."""
    if width == 8:
        lines = {b for b in range(8) if bits >> b & 1}
    elif width == 4:
        lines = {b % 4 for b in range(8) if bits >> b & 1}
    else:
        return ""
    return " -> " + ",".join(f"IO{n}" for n in sorted(lines))


def send(mcu, cmd, wait=0.3):
    """Send one command, return the Nucleo's reply lines."""
    mcu.write(cmd.encode() + b"\n")
    replies = []
    end = time.monotonic() + wait
    while time.monotonic() < end:
        mcu.timeout = max(0.0, end - time.monotonic())
        line = mcu.readline().decode(errors="replace").strip()
        if line:
            replies.append(line)
    return replies


# c<n>: delay block y1..y128 (PRBS reads); cp<n>: the same with crafted
# patterns (also per IO line); cw<n>: the Au's write sampling, skew
# s = data tap - CLK tap, -31..31
CAL_KINDS = {
    "read":    {"cmd": "c",  "tag": "CAL",  "name": "y",   "lo": 1, "hi": 128},
    "pattern": {"cmd": "cp", "tag": "CAL",  "name": "y",   "lo": 1, "hi": 128},
    "write": {"cmd": "cw", "tag": "CALW", "name": "s",   "lo": -31, "hi": 31},
    "harvest": {"cmd": "ch", "tag": "CAL",  "name": "y",   "lo": 1, "hi": 128},
}

# --save: the error kinds worth keeping per mode (read errors; a loop WRITE
# is often a read error that repeats), and where the data comes from
SAVE_KINDS = {"loop": {"READ", "READ2", "WRITE"}, "read": {"READ"}, "loopprbs": {"READ", "READ2", "WRITE"}}
SAVE_SOURCE = {"loop": "loop", "read": "prbs", "loopprbs": "prbs"}
HARV_MAX = 512                  # HARV_MAX in the Nucleo firmware


def load_harvest(files):
    """The transfers in the --save files, without duplicates: a list of
    (source, seed, index) and their common length."""
    seen = {}
    lengths = set()
    for name in files:
        try:
            with open(name) as fh:
                for no, raw in enumerate(fh, 1):
                    line = raw.split("#", 1)[0].split()
                    if not line:
                        continue
                    if len(line) < 4 or line[0] not in ("loop", "prbs") or not all(
                            x.isdigit() for x in line[1:4]):
                        sys.exit(f"{name}:{no}: expected '<loop|prbs> <seed> <length> <transfer> ...'")
                    src, seed, length, idx = line[0], int(line[1]), int(line[2]), int(line[3])
                    lengths.add(length)
                    seen.setdefault((src, seed, idx), None)
        except OSError as e:
            sys.exit(f"--harvest: {e}")
    if not seen:
        sys.exit("--harvest: no transfers in " + ", ".join(files))
    if len(lengths) > 1:
        sys.exit("--harvest: the transfers have different lengths ("
                 + ", ".join(map(str, sorted(lengths))) + "); use files of one --length")
    return list(seen), lengths.pop()


def upload_harvest(mcu, entries):
    """Send the harvested transfers to the Nucleo (hc, then h<seed>:<i>
    each, quietly) and check that it has them all."""
    r = send(mcu, "hc")
    if not any(l.startswith("harvest:") for l in r):
        sys.exit(f"the Nucleo doesn't know h<n> (needs {FIRMWARE} with harvesting)")
    for src, seed, idx in entries:
        mcu.write(f"h{'p' if src == 'prbs' else ''}{seed}:{idx}\n".encode())
        time.sleep(0.005)       # the Nucleo's serial receive buffer is small
    r = send(mcu, "h?")
    m = [re.match(r"harvest: (\d+) transfers", l) for l in r]
    got = next((int(x.group(1)) for x in m if x), None)
    if got != len(entries):
        sys.exit(f"the Nucleo has {got} harvested transfers, sent {len(entries)}:\n  "
                 + "\n  ".join(r))


def map_char(b):
    """. = clean, 1-9 = bad transfers, # = 10 or more, blank = not measured"""
    return " " if b is None else "." if b == 0 else str(b) if b < 10 else "#"


def calibrate(mcu, per_y, kind="read", want_map=False):
    """Run c<per_y> (or cw<per_y>) on the Nucleo, print the map and its
    verdict. Returns the y (CLK tap for writes) it set, or None (no clean
    run, or stopped); with want_map also the map {y: bad transfers}. The
    write calibration also prints a map per IO line."""
    ck = CAL_KINDS[kind]
    tag, name = ck["tag"], ck["name"]
    mcu.reset_input_buffer()
    mcu.write(f"{ck['cmd']}{per_y}\n".encode())
    bad = {}
    per_line = {}                       # write: s -> bad writes per IO line
    info = []                           # write: per-line windows etc.
    result = None
    new_y = None
    interrupted = False
    last_rx = time.monotonic()
    while True:
        try:
            mcu.timeout = 0.5
            line = mcu.readline().decode(errors="replace").strip()
        except KeyboardInterrupt:
            if interrupted:
                sys.exit("\ninterrupted")
            interrupted = True
            mcu.write(b"x\n")           # the Nucleo stops and keeps its y
            print("\ncalibration interrupted")
            last_rx = time.monotonic()
            continue
        if not line:
            if time.monotonic() - last_rx > 10:
                sys.exit("\nno answer from the Nucleo during calibration")
            continue
        last_rx = time.monotonic()
        f = line.split()
        if line.startswith(("CALY ", "CALW ")) and f[1].lstrip("-").isdigit():
            y, b = int(f[1]), int(f[2])
            bad[y] = b
            if len(f) >= 12:
                per_line[y] = [int(x) for x in f[4:12]]
            print(f"\rcalibrating: {name}{y}  ", end="", flush=True)
        elif line == f"{tag} END":
            break
        elif kind == "write" and line.startswith("CALW: set"):
            result = line
            m = re.search(r"set CLK tap (\d+)", line)
            new_y = int(m.group(1)) if m else None
        elif kind == "write" and line.startswith(("CALW: all lines", "CALW: no common", "CALW: IO")):
            info.append(line)
        elif kind != "write" and line.startswith(f"{tag}: clean"):
            result = line
            m = re.search(rf"set {name}(-?\d+)", line)
            new_y = int(m.group(1)) if m else None
        elif line.startswith(f"{tag}:"):
            if result is None and not line.startswith((f"{tag}: k", f"{tag}: s-31",
                                                       f"{tag}: patterns", f"{tag}: note")):
                result = line
            else:
                print("\rNucleo " + line + " " * 10)
        else:
            print("\rNucleo: " + line + " " * 10)
    print("\r" + " " * 30 + "\r", end="")
    if kind == "write":
        # one row of 63 s values for all lines, then one per IO line in use
        lo, hi = ck["lo"], ck["hi"]
        scale = [" "] * (hi - lo + 1)      # s = -31, 0, 31 over their columns
        for v in (lo, 0, hi):
            t = str(v)
            at = min(max(v - lo - (len(t) - 1) // 2, 0), hi - lo + 1 - len(t))
            scale[at:at + len(t)] = t
        print(f"  {'s':5s}  " + "".join(scale))
        print(f"  {'any':5s}  " + "".join(map_char(bad.get(x)) for x in range(lo, hi + 1)))
        if per_line:
            for k in range(8):
                row = [per_line[x][k] if x in per_line else None for x in range(lo, hi + 1)]
                print(f"  {'IO' + str(k):5s}  " + "".join(map_char(r) for r in row))
        for l in info:
            print("Nucleo " + l)
    else:
        # the map, 32 values per row
        for start in range(ck["lo"], ck["hi"] + 1, 32):
            row = "".join(map_char(bad.get(y)) for y in range(start, start + 32))
            print(f"  {name}{start:4d}..{min(start + 31, ck['hi']):3d}  {row}")
        if per_line:
            # bad reads per IO line (pattern calibration), one row of
            # y1..y128 each, with a tick every 8 y
            lo, hi = ck["lo"], ck["hi"]
            scale = "".join("|" if y % 8 == 0 else " " for y in range(lo, hi + 1))
            print(f"  {'per line':8s} {name}{lo}..{hi}, | every 8")
            print(f"  {'':5s}  {scale}")
            for k in range(8):
                row = "".join(map_char(per_line[y][k] if y in per_line else None)
                              for y in range(lo, hi + 1))
                print(f"  {'IO' + str(k):5s}  {row}")
    print("Nucleo " + (result or f"{tag}: no result"))
    # the settings lines that follow CAL END
    end = time.monotonic() + 0.5
    while time.monotonic() < end:
        mcu.timeout = max(0.0, end - time.monotonic())
        line = mcu.readline().decode(errors="replace").strip()
        if line.startswith(("Bus:", "Au input delay")):
            print("Nucleo " + line)
    return (new_y, bad) if want_map else new_y


def run_transfers(mcu, count, max_errors, nbytes, width, on_err=None, quiet=False):
    """Run r<count> on the Nucleo and show its progress. on_err(index, kind)
    is called for each ERR line; quiet leaves the ERR lines out. Ctrl-C asks
    the Nucleo to stop and waits for its summary, a second Ctrl-C quits.
    Returns (done, errs, {kind: n}, ms, stopped)."""
    mcu.reset_input_buffer()
    mcu.write(f"r{count}\n".encode())
    errors = 0
    stop_sent = False
    end_line = None
    last_rx = time.monotonic()

    def stop(why):
        """Ask the Nucleo to stop; it still sends its END line."""
        nonlocal stop_sent
        if stop_sent:
            return
        mcu.write(b"x\n")
        stop_sent = True
        print(f"\nstopping: {why}")

    def progress(done, errs, ms):
        rate = done * 1000.0 / ms if ms else 0.0
        total = f"/{count}" if count else ""
        print(f"\r{done}{total} transfers, {errs} bad, {rate:,.0f}/s,"
              f" {rate * nbytes / 1e6:.2f} MB/s  ", end="", flush=True)

    while end_line is None:
        try:
            mcu.timeout = 0.5
            line = mcu.readline().decode(errors="replace").strip()
            if not line:
                silent = time.monotonic() - last_rx
                if stop_sent and silent > 3:
                    sys.exit("\nno summary from the Nucleo")
                if silent > 5:
                    stop("nothing from the Nucleo for 5 s")
                continue
            last_rx = time.monotonic()
            if line.startswith("LOOP:"):
                if not quiet:
                    print("Nucleo " + line)
            elif line.startswith("PROG "):
                done, errs, ms = (int(x) for x in line.split()[1:4])
                progress(done, errs, ms)
            elif line.startswith("ERR "):
                errors += 1
                if not quiet:
                    m = re.search(r"bits ([0-9A-Fa-f]{2})", line)
                    extra = io_lines(int(m.group(1), 16), width) if m else ""
                    print("\r" + line + extra + " " * 10)
                k = re.match(r"ERR (\d+) (\w+):", line)
                if on_err and k:
                    on_err(int(k.group(1)), k.group(2))
                if max_errors and errors >= max_errors:
                    stop(f"{errors} bad transfers (max errors)")
            elif line.startswith(("GOT:", "WANT:", "AGAIN:", "SEED:")):
                if not quiet:
                    print("   " + line)
            elif line.startswith("END "):
                end_line = line
            else:
                print("\rNucleo: " + line + " " * 10)
        except KeyboardInterrupt:
            if stop_sent:
                sys.exit("\ninterrupted")
            stop("interrupted")
            last_rx = time.monotonic()

    # END <done> <errors> <kind> <n> ... ms <ms>[ stopped]
    f = end_line.split()
    done, errs = int(f[1]), int(f[2])
    i_ms = f.index("ms")
    kinds = dict(zip(f[3:i_ms:2], (int(x) for x in f[4:i_ms:2])))
    ms = int(f[i_ms + 1])
    progress(done, errs, ms)
    print()
    return done, errs, kinds, ms, "stopped" in f


def clean_run(ys):
    """The longest run of consecutive y values in ys, as (first, last), or None."""
    best = None
    run_a = None
    for y in range(1, 130):
        if y in ys:
            if run_a is None:
                run_a = y
            if best is None or y - run_a > best[1] - best[0]:
                best = (run_a, y)
        else:
            run_a = None
    return best


def fmt_run(r):
    return f"y{r[0]}..y{r[1]}" if r else "none"


AUTO_PER_EDGE = 100             # most harvested transfers per edge and round
AUTO_ROUNDS = 4                 # harvest + replay rounds at most
AUTO_STEPS = 3                  # round 1: y steps outwards when an edge finds nothing
AUTO_ROUND_READS = 200          # reads per transfer and y in the replays between rounds


def auto_calibrate(mcu, args, width, entries):
    """--auto: PRBS window, then harvest at its edges and replay, at the
    edges of each new window until a harvest finds nothing new, then
    --auto-repeats replays; y = the middle of the longest run of y values
    clean in the PRBS sweep and in every final replay. Returns that y, or
    None. entries (from --harvest) are replayed too."""
    known = dict.fromkeys(entries)          # (source, seed, index), in order
    nbytes = 2 * args.length
    save_name = args.save or time.strftime("harvest_%Y%m%d_%H%M%S.txt")
    try:
        save = open(save_name, "a")
    except OSError as e:
        sys.exit(f"--save: {e}")
    save.write(f"# {time.strftime('%Y-%m-%d %H:%M:%S')} --auto --length {args.length}"
               + (f" -i {args.init}" if args.init else "") + "\n")
    save.flush()
    seed_base = int(time.time()) & 0xFFFFFFFF  # new data in every session
    runs = 0

    def harvest_at(y, cap):
        nonlocal runs
        seed = (seed_base + runs) & 0xFFFFFFFF
        runs += 1
        send(mcu, f"y{y}")
        send(mcu, f"z{seed}")
        new = []

        def on_err(idx, kind):
            if kind in SAVE_KINDS["loop"]:
                e = ("loop", seed, idx)
                if e not in known and e not in new:
                    new.append(e)
                    save.write(f"loop {seed} {args.length} {idx} {kind} y{y}\n")
                    save.flush()

        print(f"harvest at y{y} (seed {seed}, up to {args.auto_xfers:,} transfers, {cap} failures):")
        done, errs, _, _, _ = run_transfers(mcu, args.auto_xfers, cap, nbytes, width,
                                            on_err, quiet=True)
        rate = f", 1 in {done // errs:,}" if errs else ""
        print(f"  y{y}: {errs} bad of {done:,}{rate}, {len(new)} new")
        return new

    def replay(reads):
        upload_harvest(mcu, list(known))
        return calibrate(mcu, reads, "harvest", want_map=True)[1]

    print("== auto: PRBS window")
    new_y, bad = calibrate(mcu, args.calibrate or 5000, "read", want_map=True)
    if new_y is None:
        save.close()
        return None
    prbs_clean = {y for y, b in bad.items() if b == 0}
    window = clean_run(prbs_clean)
    print(f"== auto: PRBS window {fmt_run(window)}")
    edges = {"early": window[0] - 1, "late": window[1] + 1}
    active = {"early": True, "late": True}
    for rnd in range(1, AUTO_ROUNDS + 1):
        found = 0
        for side, way in (("early", -1), ("late", 1)):
            if not active[side]:
                continue
            room = HARV_MAX - len(known)
            sides_left = sum(active.values())
            cap = min(AUTO_PER_EDGE, room // sides_left if sides_left else room)
            if cap < 1:
                print(f"== auto: the list is full ({HARV_MAX} transfers)")
                active = {"early": False, "late": False}
                break
            print(f"== auto round {rnd}, {side} edge")
            y = edges[side]
            new = []
            for step in range(AUTO_STEPS + 1):
                if not 1 <= y <= 128:
                    break
                new = harvest_at(y, cap)
                # round 1 starts at the PRBS edge: if random data fails too
                # rarely there, go further out; later rounds stop instead
                if new or rnd > 1:
                    break
                y += way
            if not new:
                active[side] = False
                print(f"   {side} edge: nothing new, done")
            for e in new:
                known.setdefault(e, None)
            found += len(new)
        if not found or not known:
            break
        print(f"== auto round {rnd}: replay of {len(known)} transfers")
        hb = replay(AUTO_ROUND_READS)
        window = clean_run({y for y, b in hb.items() if b == 0})
        if window is None:
            print("== auto: the harvested transfers leave no clean y")
            save.close()
            return None
        print(f"== auto round {rnd}: harvested window {fmt_run(window)}")
        edges = {"early": window[0] - 1, "late": window[1] + 1}
    save.close()
    print(f"== auto: {len(known)} harvested transfers (new ones in {save_name})")

    clean = set(prbs_clean)
    results = [f"PRBS {args.calibrate or 5000} reads: {fmt_run(clean_run(prbs_clean))}"]
    if known:
        for r in range(1, args.auto_repeats + 1):
            print(f"== auto: final replay {r}/{args.auto_repeats}, {args.auto_reads} reads each")
            hb = replay(args.auto_reads)
            ok = {y for y, b in hb.items() if b == 0}
            results.append(f"replay {r}: {fmt_run(clean_run(ok))}")
            clean &= ok
    best = clean_run(clean)
    print("== auto: clean windows")
    for l in results:
        print("   " + l)
    print(f"   clean in all: {fmt_run(best)}")
    if best is None:
        return None
    y = (best[0] + best[1]) // 2
    send(mcu, f"y{y}")
    width_y = best[1] - best[0] + 1
    print(f"== auto: set y{y} ({width_y} clean values"
          + (", narrow: little margin" if width_y < 5 else "") + ")")
    if args.init:
        print("   as -i: " + re.sub(r"(^|,)y\d+", rf"\1y{y}", args.init)
              if re.search(r"(^|,)y\d+", args.init) else f"   as -i: {args.init},y{y}")
    return y


def main():
    ap = argparse.ArgumentParser(description=(__doc__ or "").split("\n")[0])
    ap.add_argument("--nucleo", metavar="PORT", default="auto",
                    help="Nucleo ST-LINK VCP port (default: auto-detect)")
    ap.add_argument("-n", "--count", type=int, default=10000,
                    help="transfers (default 10000; 0 = until Ctrl-C)")
    ap.add_argument("--length", type=int, default=256,
                    help="bytes per transfer, even, 2..256 (default 256)")
    ap.add_argument("--seed", type=int, default=1,
                    help="seed for the data (default 1)")
    ap.add_argument("--only", metavar="T", type=int, default=0,
                    help="repeat transfer T (its data for this seed) on every iteration, to test one failing pattern (default 0 = off)")
    ap.add_argument("--dump", action="store_true",
                    help="print the bytes read, written and read again (hex) for each error")
    ap.add_argument("--max-errors", type=int, default=100,
                    help="stop after this many bad transfers (default 100; 0 = never)")
    ap.add_argument("-i", "--init", metavar="SETTINGS",
                    help="Nucleo settings to send first, as for serial_test.py, e.g. f100,l8,q1,y64")
    ap.add_argument("--settle", type=float, default=1.0,
                    help="seconds to wait after -i before testing (default 1)")
    ap.add_argument("--mode", choices=MODES, default="loop",
                    help="loop: write + read back (default); read / write: PRBS, one direction only; loopprbs: loop with the PRBS data (no address phase)")
    ap.add_argument("--calibrate", metavar="N", type=int, nargs="?", const=1000,
                    help="first calibrate y with N PRBS reads per y (default 1000)")
    ap.add_argument("--wcalibrate", metavar="N", type=int, nargs="?", const=1000,
                    help="first calibrate the Au's write sampling with N PRBS writes per skew value (default 1000)")
    ap.add_argument("--pcalibrate", metavar="N", type=int, nargs="?", const=1000,
                    help="calibrate y with N reads per y of 12 crafted buffers (crosstalk, isolated pulses, PRBS7 per line, switching, long runs), stored with loop writes; runs after --calibrate / --wcalibrate (default 1000)")
    ap.add_argument("--pcontext", metavar="CTX", default="0",
                    help="with --pcalibrate: read the real bytes around the IO1 crosstalk failure (seed 1 transfer 4366010 byte 171) in random surroundings instead of the 12 buffers. L = +-L bytes (171+ = the whole transfer), B:A = B before and A after, B:A:K = and byte 171+K inverted (K signed), B:A:K:M = only the lines in hex mask M flipped. Default 0 = off")
    ap.add_argument("--save", metavar="FILE",
                    help="append the transfers that fail with a read error to FILE, for --harvest (loop, read and loopprbs modes); never read back")
    ap.add_argument("--hcalibrate", metavar="N", type=int, nargs="?", const=100,
                    help="calibrate y with N reads per y of each transfer in the --harvest files, stored with loop writes; runs last (default 100)")
    ap.add_argument("--harvest", metavar="FILE", action="append", default=[],
                    help="a file written by --save, replayed by --hcalibrate or --auto (may be given more than once; the only way harvest files are read)")
    ap.add_argument("--auto", action="store_true",
                    help="calibrate y automatically: PRBS window (--calibrate N reads per y, default 5000), harvest at its edges, replay, repeat at the new edges, then --auto-repeats final replays; new transfers go to --save FILE (default harvest_<date>_<time>.txt), only --harvest files are replayed too (none are picked up automatically). Loop mode only")
    ap.add_argument("--auto-xfers", metavar="N", type=int, default=2000000,
                    help="with --auto: transfers per harvest run at most (default 2000000)")
    ap.add_argument("--auto-reads", metavar="N", type=int, default=2000,
                    help="with --auto: reads per harvested transfer and y in the final replays (default 2000)")
    ap.add_argument("--auto-repeats", metavar="R", type=int, default=3,
                    help="with --auto: final replays; y must be clean in all (default 3)")
    ap.add_argument("--cal-only", action="store_true",
                    help="with --calibrate / --wcalibrate / --pcalibrate / --hcalibrate / --auto: stop after the calibration")
    args = ap.parse_args()

    if args.count < 0:
        sys.exit("--count must be 0 or more")
    if not 1 <= args.length <= 256 or (LEN_EVEN and args.length % 2):
        sys.exit("--length must be " + ("even, 2..256" if LEN_EVEN else "1..256"))
    if not 0 <= args.seed <= 0xFFFFFFFF:
        sys.exit("--seed must be 0..4294967295")
    if not 0 <= args.only <= 0xFFFFFFFF:
        sys.exit("--only must be 0..4294967295")
    if args.calibrate is not None and args.calibrate < 1:
        sys.exit("--calibrate must be 1 or more")
    if args.wcalibrate is not None and args.wcalibrate < 1:
        sys.exit("--wcalibrate must be 1 or more")
    if not re.fullmatch(r"\d+(:\d+(:[+-]?\d+(:[0-9A-Fa-f]{1,2})?)?)?", args.pcontext):
        sys.exit("--pcontext must be L, B:A, B:A:K or B:A:K:M (e.g. 4, 4:0, 4:4:-3, 3:0:-3:04)")
    if args.pcontext != "0" and args.pcalibrate is None:
        sys.exit("--pcontext needs --pcalibrate")
    if args.pcalibrate is not None and args.pcalibrate < 1:
        sys.exit("--pcalibrate must be 1 or more")
    if args.cal_only and not args.auto and all(x is None for x in (
            args.calibrate, args.wcalibrate, args.pcalibrate, args.hcalibrate)):
        sys.exit("--cal-only needs --calibrate, --wcalibrate, --pcalibrate, --hcalibrate or --auto")
    if args.hcalibrate is not None and args.hcalibrate < 1:
        sys.exit("--hcalibrate must be 1 or more")
    if args.auto:
        if args.mode != "loop":
            sys.exit("--auto harvests with loop transfers: --mode loop only")
        if args.pcalibrate is not None or args.hcalibrate is not None:
            sys.exit("--auto does its own read calibration: no --pcalibrate / --hcalibrate")
        if args.auto_xfers < 1 or args.auto_reads < 1 or args.auto_repeats < 1:
            sys.exit("--auto-xfers, --auto-reads and --auto-repeats must be 1 or more")
    elif (args.hcalibrate is None) != (not args.harvest):
        sys.exit("--hcalibrate and --harvest go together (or --harvest with --auto)")
    if args.save and args.mode not in SAVE_KINDS:
        sys.exit(f"--save works with --mode {', '.join(SAVE_KINDS)} (writes don't depend on y)")
    if args.save and args.cal_only and not args.auto:
        sys.exit("--save needs a test run, not --cal-only")
    harvest = []
    if args.harvest:
        harvest, hlen = load_harvest(args.harvest)
        if len(harvest) > HARV_MAX:
            print(f"--harvest: {len(harvest)} transfers, using the first {HARV_MAX}")
            harvest = harvest[:HARV_MAX]
        if hlen != args.length:
            print(f"--harvest: the transfers are {hlen} bytes, using --length {hlen}")
            args.length = hlen
    init_cmds = []
    if args.init:
        try:
            init_cmds = parse_init(args.init)
        except ValueError as e:
            sys.exit(f"-i: {e}")

    m_name = args.nucleo
    if m_name == "auto":
        m_name = find_port("/dev/serial/by-id/*STMicroelectronics_STLINK*", "ST-LINK VCP port")
    mcu = serial.Serial(m_name, 115200, timeout=1)
    mcu.reset_input_buffer()

    if init_cmds:
        print("Nucleo setup: " + " ".join(init_cmds))
        nucleo_init(mcu, init_cmds, args.settle)

    replies = []
    for cmd in (f"n{args.length}", f"z{args.seed}", f"o{args.only}", f"v{int(args.dump)}",
                f"m{MODES[args.mode]}", "?"):
        replies += send(mcu, cmd)
    bad = [l for l in replies if "must be" in l]
    if bad:
        sys.exit("Nucleo rejected the loop settings:\n  " + "\n  ".join(bad))
    bus = [l for l in replies if l.startswith("Bus:")]
    loop = [l for l in replies if l.startswith("Loop:")]
    if not bus or not loop:
        sys.exit(f"no 'Bus:'/'Loop:' reply from the Nucleo (is it running {FIRMWARE} with r<n>?)")
    if args.mode != "loop" and "mode" not in loop[-1]:
        sys.exit(f"the Nucleo doesn't know m<n> (needs {FIRMWARE} with the PRBS tests)")
    if args.only and "only" not in loop[-1]:
        sys.exit(f"the Nucleo doesn't know o<n> (needs {FIRMWARE} with --only support)")
    m = re.match(r"Bus: (\d+) line", bus[-1])
    width = int(m.group(1)) if m else 0
    if not init_cmds:
        clk = [l for l in replies if l.startswith("CLK:")]
        for l in clk[-1:] + bus[-1:]:
            print("Nucleo " + l)

    # reads first: the write calibration reads its results back
    cal_ok = True
    if args.calibrate is not None and not args.auto:
        if calibrate(mcu, args.calibrate) is None:
            cal_ok = False
            if not args.cal_only:
                sys.exit("calibration found no clean y; not testing")
    if args.wcalibrate is not None and cal_ok:
        if calibrate(mcu, args.wcalibrate, "write") is None:
            cal_ok = False
            if not args.cal_only:
                sys.exit("write calibration found no clean skew; not testing")
    # last: the patterns are stored with loop writes, so writes must work
    if args.pcalibrate is not None and cal_ok:
        r = send(mcu, f"g{args.pcontext}")
        if not any(l.startswith("cp context") for l in r):
            sys.exit(f"the Nucleo doesn't know g<n> (needs {FIRMWARE} with --pcontext support)")
        if args.pcontext != "0":
            print("Nucleo " + [l for l in r if l.startswith("cp context")][0])
        if calibrate(mcu, args.pcalibrate, "pattern") is None:
            cal_ok = False
            if not args.cal_only:
                sys.exit("pattern calibration found no clean y; not testing")
    # --auto: after --wcalibrate, harvesting needs working writes
    if args.auto and cal_ok:
        if auto_calibrate(mcu, args, width, harvest) is None:
            cal_ok = False
            if not args.cal_only:
                sys.exit("automatic calibration found no clean y; not testing")
        send(mcu, f"z{args.seed}")      # the harvest runs used their own seeds
    if harvest and cal_ok and not args.auto:
        upload_harvest(mcu, harvest)
        if calibrate(mcu, args.hcalibrate, "harvest") is None:
            cal_ok = False
            if not args.cal_only:
                sys.exit("harvest calibration found no clean y; not testing")
    if args.cal_only:
        return 0 if cal_ok else 1

    save = None
    saved = 0
    if args.save:
        # the y the run uses (a calibration may have changed it)
        bus_now = [l for l in send(mcu, "?") if l.startswith("Bus:")]
        m = re.search(r"delay block (y\d+ k\d+|bypassed)", bus_now[-1] if bus_now else "")
        y_now = m.group(1).split()[0] if m else "y?"
        try:
            save = open(args.save, "a")
        except OSError as e:
            sys.exit(f"--save: {e}")
        save.write(f"# {time.strftime('%Y-%m-%d %H:%M:%S')} {args.mode} -n {args.count}"
                   f" --seed {args.seed} --length {args.length}"
                   + (f" -i {args.init}" if args.init else "") + f" ({y_now})\n")
        save.flush()

    def save_err(idx, kind):
        nonlocal saved
        if save and kind in SAVE_KINDS[args.mode]:
            save.write(f"{SAVE_SOURCE[args.mode]} {args.seed} {args.length}"
                       f" {idx} {kind} {y_now}\n")
            save.flush()
            saved += 1

    # bytes per transfer: loop writes and reads them, PRBS one way only
    nbytes = (2 if args.mode.startswith("loop") else 1) * args.length
    done, errs, kinds, ms, stopped = run_transfers(mcu, args.count, args.max_errors,
                                                   nbytes, width, save_err)
    detail = ", ".join(f"{k} {v}" for k, v in kinds.items() if v)
    way = {"loop": "each way", "loopprbs": "each way", "read": "read", "write": "written"}[args.mode]
    print(f"{done - errs}/{done} transfers OK" + (f" ({detail})" if detail else "")
          + f", {done * args.length:,} bytes {way} in {ms / 1000:.1f} s"
          + (", stopped early" if stopped else ""))
    if save:
        save.close()
        print(f"{saved} failing transfers appended to {args.save}")
    return 1 if errs else 0


if __name__ == "__main__":
    sys.exit(main())
