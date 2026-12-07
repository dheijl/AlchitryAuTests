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
}


def map_char(b):
    """. = clean, 1-9 = bad transfers, # = 10 or more, blank = not measured"""
    return " " if b is None else "." if b == 0 else str(b) if b < 10 else "#"


def calibrate(mcu, per_y, kind="read"):
    """Run c<per_y> (or cw<per_y>) on the Nucleo, print the map and its
    verdict. Returns the y (CLK tap for writes) it set, or None (no clean
    run, or stopped). The write calibration also prints a map per IO line."""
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
    return new_y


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
    ap.add_argument("--cal-only", action="store_true",
                    help="with --calibrate / --wcalibrate: stop after the calibration")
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
    if args.cal_only and args.calibrate is None and args.wcalibrate is None and args.pcalibrate is None:
        sys.exit("--cal-only needs --calibrate, --wcalibrate or --pcalibrate")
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
    if args.calibrate is not None:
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
    if args.cal_only:
        return 0 if cal_ok else 1

    mcu.reset_input_buffer()
    mcu.write(f"r{args.count}\n".encode())

    errors = 0
    stop_sent = False
    end_line = None
    last_rx = time.monotonic()
    # bytes per transfer: loop writes and reads them, PRBS one way only
    nbytes = (2 if args.mode.startswith("loop") else 1) * args.length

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
        total = f"/{args.count}" if args.count else ""
        print(f"\r{done}{total} transfers, {errs} bad, {rate:,.0f}/s,"
              f" {rate * nbytes / 1e6:.2f} MB/s  ", end="", flush=True)

    # Ctrl-C asks the Nucleo to stop and waits for its summary; a second
    # Ctrl-C quits at once
    while end_line is None:
        try:
            mcu.timeout = 0.5
            line = mcu.readline().decode(errors="replace").strip()
            if not line:
                quiet = time.monotonic() - last_rx
                if stop_sent and quiet > 3:
                    sys.exit("\nno summary from the Nucleo")
                if quiet > 5:
                    stop("nothing from the Nucleo for 5 s")
                continue
            last_rx = time.monotonic()
            if line.startswith("LOOP:"):
                print("Nucleo " + line)
            elif line.startswith("PROG "):
                done, errs, ms = (int(x) for x in line.split()[1:4])
                progress(done, errs, ms)
            elif line.startswith("ERR "):
                errors += 1
                m = re.search(r"bits ([0-9A-Fa-f]{2})", line)
                extra = io_lines(int(m.group(1), 16), width) if m else ""
                print("\r" + line + extra + " " * 10)
                if args.max_errors and errors >= args.max_errors:
                    stop(f"{errors} bad transfers (--max-errors)")
            elif line.startswith(("GOT:", "WANT:", "AGAIN:", "SEED:")):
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
    detail = ", ".join(f"{k} {v}" for k, v in kinds.items() if v)
    way = {"loop": "each way", "loopprbs": "each way", "read": "read", "write": "written"}[args.mode]
    print(f"{done - errs}/{done} transfers OK" + (f" ({detail})" if detail else "")
          + f", {done * args.length:,} bytes {way} in {ms / 1000:.1f} s"
          + (", stopped early" if "stopped" in f else ""))
    return 1 if errs else 0


if __name__ == "__main__":
    sys.exit(main())
