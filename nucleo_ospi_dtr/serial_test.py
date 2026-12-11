#!/usr/bin/env python3
"""Round-trip test: PC -> Au serial port -> OCTOSPI DTR -> Nucleo -> OCTOSPI DTR -> Au -> PC.

What alchitry_top does with the serial port (1 Mbaud, 8N1):
  - every character received is echoed back and stored in the transmit buffer
  - a newline raises DRQ; the Nucleo (Nucleo_OSPI_DTR) then READs 196 bytes (the
    line, then 0xFF filler) and WRITEs its fixed test text
  - every byte the Nucleo wrote is echoed to the serial port

Per iteration this script sends one line and checks:
  1. the echo of the line
  2. the bytes the Nucleo wrote (WRITE, Nucleo -> Au)
  3. with --nucleo: the Nucleo's debug output ("RX: <hex>"), which must be
     the line followed by 0xFF filler (READ, Au -> Nucleo)

Usage:
  ./serial_test.py                       # 10 lines, Au port auto-detected
  ./serial_test.py -n 100 --nucleo auto  # also check READ data via the Nucleo
  ./serial_test.py --port /dev/ttyUSB1 --length 120 -v
  ./serial_test.py -n 100 -i f50,l8,q0,y40   # set up the Nucleo first (implies --nucleo auto)
  ./serial_test.py -n 100 -i 50,8        # f50,l8: positional order f,l
  ./serial_test.py -n 200 --start 25200 -i f110,l8,q1,y60  # lines 25200..25399
  ./serial_test.py -n 10000 --random --length 196 -i f110,l8,q1,y52  # random data
  ./serial_test.py -n 1000 --random --length 196 -i f110,l8,q1,y52,e1  # random writes too
  ./serial_test.py -n 100 -i f100,s2,q0,l8,k2,y68,j0,i15   # SDR data, sample shift

Things to know:
  - Lines are at most 196 bytes, the size of the Nucleo's transfers. The
    Nucleo would not read the rest of a longer line.
  - --nucleo needs the ST-LINK virtual COM port to itself (close any
    serial monitor first) and relies on the Nucleo firmware printing
    "TX: <hex>"/"RX: <hex>" lines at 115200 baud, as Nucleo_OSPI_DTR does.
  - The Au port is found as the `-if01-port0` entry in /dev/serial/by-id/
    (interface 1 of the Au's FTDI chip; interface 0 is used by the loader).
    Use --port if that doesn't match.
  - Bus width, CLK rate, DQS and the delay block are Nucleo settings (l<n>,
    f<MHz>, q<n> DQS, y<n>/k<n> delay block unit/tap, d<n> dummy cycles,
    w<n> warmup read bytes, e<n> write data: e0 fox text, e1 echo of the
    read, so that --random tests the write path too).
    s<n> data mode: s0 DTR, s1 SDR, s2 SDR with sample shift (DTR needs the
    sample shift off; SDR needs the Au bitstream of 2026-12-11 or later and
    never uses DQS). Without -i the script uses whatever the
    Nucleo has. With -i it sends them first, prints the Nucleo's resulting
    settings ("CLK: ..." / "Bus: ...") and waits --settle seconds before the
    first line. Settings last until the Nucleo resets.
  - Dummy cycles (d<n>): the Au design has a fixed count, DUMMY = 8 in
    src/alchitry_top.sv. A different d<n> only works after changing DUMMY to
    the same value (2..15) and rebuilding/reflashing the Au; otherwise every
    READ is shifted by the difference and fails. Writes are not affected.
"""

import argparse
import glob
import random
import sys
import time

try:
    import serial
except ImportError:
    sys.exit("pyserial is needed: apt install python3-serial (or pip install pyserial)")

BAUD = 1_000_000

# What the Nucleo writes (tqbf, as in Nucleo_OSPI_DTR src/main.cpp; its
# write padding never reaches the Au's buffer). With
# --nucleo the expected bytes are taken from its "TX:" line instead.
_FOX = ("the quick brown fox jumps over the lazy dog0123456789"
        "THE QUICK BROWN FOX JUMPS OVER THE LAZY DOG\r\n")
MCU_TX = (_FOX * 2).encode()

# The Nucleo always reads len(MCU_TX) bytes, so a longer line would be cut
# off. (The FPGA's transmit buffer itself holds 255.)
MAX_LINE = len(MCU_TX)


def find_port(pattern, what):
    ports = sorted(glob.glob(pattern))
    if len(ports) == 1:
        return ports[0]
    if not ports:
        sys.exit(f"no {what} found ({pattern}); give the port explicitly")
    sys.exit(f"several {what} candidates, pick one: " + " ".join(ports))


# --random: any byte except the newline, which would end the line early
_RANDOM_BYTES = bytes(b for b in range(256) if b != 0x0A)


def make_line(i, length, seed=None):
    """Test line `i` of `length` bytes, newline included: the 6-digit line
    number and a space, then a printable ramp, or with a seed pseudo-random
    bytes (all values but 0x0A), the same for the same seed and line."""
    head = f"{i:06d} "
    n = max(0, length - len(head) - 1)
    if seed is None:
        body = bytes(0x21 + (i + k) % 94 for k in range(n))
    else:
        rng = random.Random(f"{seed}:{i}")
        body = bytes(rng.choice(_RANDOM_BYTES) for _ in range(n))
    return (head.encode() + body)[: length - 1] + b"\n"


def read_exact(port, n, timeout):
    """Read up to n bytes, waiting at most `timeout` seconds in total."""
    buf = bytearray()
    end = time.monotonic() + timeout
    while len(buf) < n and time.monotonic() < end:
        port.timeout = max(0.0, end - time.monotonic())
        buf += port.read(n - len(buf))
    return bytes(buf)


def read_mcu_line(port, prefix, timeout):
    """Next line from the Nucleo starting with `prefix`: (bytes, None), or
    (None, error). An error line from the Nucleo ("... failed ...") also ends
    the wait; it is returned as the error, for the report. Otherwise the
    error is None too (timeout or unreadable hex)."""
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        port.timeout = max(0.0, end - time.monotonic())
        line = port.readline().decode(errors="replace").strip()
        if "failed" in line.lower():
            return None, line
        if line.startswith(prefix):
            try:
                return bytes.fromhex(line[len(prefix):].strip()), None
            except ValueError:
                return None, None
    return None, None


def first_diff(got, want, verbose=False):
    """Where got and want first differ, and what the rest looks like:
    how many bytes are wrong, and whether from there on the data is all
    0xFF or shifted by a byte. With verbose, also the bytes around it."""
    k = next((k for k, (g, w) in enumerate(zip(got, want)) if g != w), None)
    if k is None:
        return f"length: got {len(got)} expected {len(want)}"
    n = min(len(got), len(want))
    bad = [j for j in range(n) if got[j] != want[j]]
    msg = f"byte {k}: got {got[k]:02x} expected {want[k]:02x}"
    if len(bad) == 1:
        msg += ", only that byte"
    else:
        msg += f", {len(bad)} bytes wrong (bytes {k}..{bad[-1]})"
        if all(b == 0xFF for b in got[k:n]):
            msg += ", all 0xFF from there on"
        elif got[k:n] == want[k - 1:n - 1]:
            msg += ", from there on one byte late"
        elif got[k:n - 1] == want[k + 1:n]:
            msg += ", from there on one byte early"
    if verbose:
        lo, hi = max(0, k - 4), min(n, k + 12)
        msg += (f"\n         bytes {lo}..{hi - 1}: got  {got[lo:hi].hex(' ')}"
                f"\n         {' ' * len(f'bytes {lo}..{hi - 1}:')} want {want[lo:hi].hex(' ')}")
    return msg


# Nucleo_OSPI_DTR commands -i accepts, with their allowed values
NUCLEO_SETTINGS = {
    "f": ("CLK MHz", range(2, 141)),
    "l": ("bus width", (1, 4, 8)),
    "s": ("data mode (0 = DTR, 1 = SDR, 2 = SDR with sample shift)", range(3)),
    "q": ("DQS", range(2)),
    "d": ("dummy cycles", range(32)),
    "y": ("delay block setting", range(129)),
    "k": ("delay block tap", range(1, 13)),
    "w": ("warmup bytes", range(0, 197, 2)),
    "e": ("write data (0 = fox text, 1 = echo of the read)", range(2)),
    "u": ("FIFO access (0 = HAL bytes, 1 = 32-bit, 2 = MDMA, 3 = MDMA quiet wait)", range(4)),
    "b": ("MDMA bursts (0 = single, 1 = SRAM side, 2 = SRAM and DR, 3 = 8 beats on x32 reads)", range(4)),
    "x": ("MDMA bytes per read request", (16, 32)),
    "a": ("MDMA write tail (0 = chained byte step, 1 = 16-bit accesses for even lengths, 2 = CPU writes the head)", range(3)),
    "i": ("Au input delay tap (all lines, or i<n>:<hex mask>)", range(32)),
    "j": ("Au CLK input delay tap", range(32)),
}


def parse_init(spec):
    """'f50,l8,q1' (any order, d<n>, y<n>, k<n> too) or '50,8' (f,l) -> ['f50', 'l8', ...]."""
    items = [x.strip().lower() for x in spec.split(",") if x.strip()]
    if items and all(x.isdigit() for x in items):
        if len(items) > 2:
            raise ValueError("positional form is f,l (at most 2 values)")
        items = [k + v for k, v in zip("fl", items)]
    cmds = []
    for x in items:
        key, val = x[:1], x[1:]
        mask = ""
        if key == "i" and ":" in val:
            # i<tap>:<hex mask>: only the lines in the mask (bit n = IOn)
            val, mask = val.split(":", 1)
            try:
                m = int(mask, 16)
            except ValueError:
                m = -1
            if not 1 <= m <= 0xFF:
                raise ValueError(f"'{x}': line mask must be hex 1..ff")
            mask = f":{m:x}"
        if key not in NUCLEO_SETTINGS or not val.isdigit():
            raise ValueError(f"'{x}': expected f<MHz>, l<n>, s<n>, q<n>, d<n>, y<n>, k<n>, w<n>, e<n>, u<n>, b<n>, i<n> or j<n>")
        what, allowed = NUCLEO_SETTINGS[key]
        if int(val) not in allowed:
            raise ValueError(f"'{x}': {what} must be one of {list(allowed)}"
                             if len(allowed) < 5 else
                             f"'{x}': {what} must be {allowed[0]}..{allowed[-1]}")
        cmds.append(key + str(int(val)) + mask)
    return cmds


def nucleo_init(mcu, cmds, settle):
    """Send the settings, show what the Nucleo reports, then let it settle."""
    replies = []
    for cmd in cmds + ["?"]:
        mcu.write(cmd.encode() + b"\n")
        end = time.monotonic() + 0.5       # f, y and k re-initialise OCTOSPI
        while time.monotonic() < end:
            mcu.timeout = max(0.0, end - time.monotonic())
            line = mcu.readline().decode(errors="replace").strip()
            if line:
                replies.append((cmd, line))
    bad = [f"{c}: {l}" for c, l in replies
           if "must be" in l or "failed" in l.lower()]
    if bad:
        sys.exit("Nucleo rejected the settings:\n  " + "\n  ".join(bad))
    # the last CLK/Bus lines are the answer to '?': the settings now in use
    for prefix in ("CLK:", "Bus:"):
        last = [l for c, l in replies if c == "?" and l.startswith(prefix)]
        if not last:
            sys.exit(f"no '{prefix}' reply from the Nucleo to '?' (is it running Nucleo_OSPI_DTR?)")
        print("Nucleo " + last[-1])
    time.sleep(settle)
    mcu.reset_input_buffer()


def main():
    ap = argparse.ArgumentParser(description=(__doc__ or "").split("\n")[0])
    ap.add_argument("--port", help="Au serial port (default: auto-detect)")
    ap.add_argument("--nucleo", metavar="PORT",
                    help="Nucleo ST-LINK VCP port, or 'auto', to also check READ data")
    ap.add_argument("-n", "--count", type=int, default=10, help="lines to send (default 10)")
    ap.add_argument("--start", type=int, default=0,
                    help="number of the first line (default 0); the number is the"
                         " start of each line, so this selects the test data")
    ap.add_argument("--random", action="store_true",
                    help="pseudo-random bytes after the line number instead of the"
                         " ramp (all values but 0x0A), for more bit patterns")
    ap.add_argument("--seed", type=int, default=1,
                    help="seed for --random (default 1); a line is the same for the"
                         " same seed and line number, so --start repeats it")
    ap.add_argument("--length", type=int, default=64,
                    help=f"line length incl. newline, 2..{MAX_LINE} (default 64)")
    ap.add_argument("--timeout", type=float, default=3.0,
                    help="seconds to wait for each reply (default 3)")
    ap.add_argument("-v", "--verbose", action="store_true", help="print every line, and the bytes around each failure")
    ap.add_argument("-i", "--init", metavar="SETTINGS",
                    help="Nucleo settings to send first, e.g. f50,l8,q1,y30 (or 50,8 = f,l;"
                         " d<n> and k<n> also accepted); implies --nucleo auto")
    ap.add_argument("--settle", type=float, default=1.0,
                    help="seconds to wait after -i before testing (default 1)")
    args = ap.parse_args()

    init_cmds = []
    if args.init:
        try:
            init_cmds = parse_init(args.init)
        except ValueError as e:
            sys.exit(f"-i: {e}")
        if not args.nucleo:
            args.nucleo = "auto"

    if not 0 <= args.start <= 999999 - max(0, args.count - 1):
        sys.exit("--start: line numbers must stay within 0..999999")
    if not 2 <= args.length <= MAX_LINE:
        sys.exit(f"--length must be 2..{MAX_LINE}")

    # the Au's FTDI chip: interface 0 = JTAG (loader), interface 1 = UART
    au_name = args.port or find_port("/dev/serial/by-id/*-if01-port0", "Au serial port")
    au = serial.Serial(au_name, BAUD, timeout=args.timeout)

    mcu = None
    if args.nucleo:
        m_name = args.nucleo
        if m_name == "auto":
            m_name = find_port("/dev/serial/by-id/*STMicroelectronics_STLINK*", "ST-LINK VCP port")
        mcu = serial.Serial(m_name, 115200, timeout=args.timeout)
        if init_cmds:
            print("Nucleo setup: " + " ".join(init_cmds))
            nucleo_init(mcu, init_cmds, args.settle)

    print(f"Au: {au_name}" + (f", Nucleo: {mcu.port}" if mcu else "")
          + f", {args.count} lines of {args.length} bytes"
          + (f", from line {args.start}" if args.start else "")
          + (f", random data (seed {args.seed})" if args.random else ""))

    fails = 0
    i = 0
    try:
        for i in range(args.count):
            n = args.start + i
            line = make_line(n, args.length, args.seed if args.random else None)
            au.reset_input_buffer()
            if mcu:
                mcu.reset_input_buffer()
            au.write(line)

            errors = []
            echo = read_exact(au, len(line), args.timeout)
            if echo != line:
                errors.append("echo " + first_diff(echo, line, args.verbose))

            mosi_want = MCU_TX
            if mcu:
                tx, err = read_mcu_line(mcu, "TX:", args.timeout)
                if tx is None:
                    errors.append(f"Nucleo: {err}" if err
                                  else "no 'TX:' line from the Nucleo")
                else:
                    mosi_want = tx

            mosi = read_exact(au, len(mosi_want), args.timeout)
            if mosi != mosi_want:
                errors.append("WRITE " + first_diff(mosi, mosi_want, args.verbose))

            if mcu:
                miso, err = read_mcu_line(mcu, "RX:", args.timeout)
                if miso is None:
                    errors.append(f"Nucleo: {err}" if err
                                  else "no 'RX:' line from the Nucleo")
                else:
                    miso_want = line + b"\xff" * (len(miso) - len(line))
                    if miso != miso_want:
                        errors.append("READ " + first_diff(miso, miso_want, args.verbose))

            extra = au.read(au.in_waiting or 0)
            if extra:
                errors.append(f"{len(extra)} unexpected extra bytes")

            if errors:
                fails += 1
                print(f"{n:6d} FAIL: " + "; ".join(errors))
            elif args.verbose:
                # random bytes would garble the terminal: show the number only
                print(f"{n:6d} ok" if args.random else f"{n:6d} ok: {line[:-1].decode()}")
    except KeyboardInterrupt:
        print("interrupted")
        args.count = i

    print(f"{args.count - fails}/{args.count} lines OK")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
