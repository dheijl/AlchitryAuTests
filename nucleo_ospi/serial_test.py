#!/usr/bin/env python3
"""Round-trip test: PC -> Au serial port -> OCTOSPI -> Nucleo -> OCTOSPI -> Au -> PC.

What alchitry_top does with the serial port (1 Mbaud, 8N1):
  - every character received is echoed back and stored in the transmit buffer
  - a newline raises DRQ; the Nucleo (Nucleo_OSPI) then READs 196 bytes (the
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

Things to know:
  - Lines are at most 196 bytes, the size of the Nucleo's transfers. The
    Nucleo would not read the rest of a longer line.
  - --nucleo needs the ST-LINK virtual COM port to itself (close any
    serial monitor first) and relies on the Nucleo firmware printing
    "TX: <hex>"/"RX: <hex>" lines at 115200 baud, as Nucleo_OSPI does.
  - The Au port is found as the `-if01-port0` entry in /dev/serial/by-id/
    (interface 1 of the Au's FTDI chip; interface 0 is used by the loader).
    Use --port if that doesn't match.
  - Bus width, CLK rate and sample shift are set on the Nucleo (l<n>,
    f<MHz>, s<n>); this script doesn't care which.
"""

import argparse
import glob
import sys
import time

try:
    import serial
except ImportError:
    sys.exit("pyserial is needed: apt install python3-serial (or pip install pyserial)")

BAUD = 1_000_000

# What the Nucleo writes (tqbf, as in Nucleo_OSPI src/main.cpp). With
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


def make_line(i, length):
    """Printable test line of `length` bytes, newline included."""
    head = f"{i:06d} "
    body = bytes(0x21 + (i + k) % 94 for k in range(max(0, length - len(head) - 1)))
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
    """Next line from the Nucleo starting with `prefix`, as bytes, or None."""
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        port.timeout = max(0.0, end - time.monotonic())
        line = port.readline().decode(errors="replace").strip()
        if line.startswith(prefix):
            try:
                return bytes.fromhex(line[len(prefix):].strip())
            except ValueError:
                return None
    return None


def first_diff(got, want):
    for k, (g, w) in enumerate(zip(got, want)):
        if g != w:
            return f"byte {k}: got {g:02x} expected {w:02x}"
    return f"length: got {len(got)} expected {len(want)}"


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--port", help="Au serial port (default: auto-detect)")
    ap.add_argument("--nucleo", metavar="PORT",
                    help="Nucleo ST-LINK VCP port, or 'auto', to also check READ data")
    ap.add_argument("-n", "--count", type=int, default=10, help="lines to send (default 10)")
    ap.add_argument("--length", type=int, default=64,
                    help=f"line length incl. newline, 2..{MAX_LINE} (default 64)")
    ap.add_argument("--timeout", type=float, default=3.0,
                    help="seconds to wait for each reply (default 3)")
    ap.add_argument("-v", "--verbose", action="store_true", help="print every line")
    args = ap.parse_args()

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

    print(f"Au: {au_name}" + (f", Nucleo: {mcu.port}" if mcu else "")
          + f", {args.count} lines of {args.length} bytes")

    fails = 0
    try:
        for i in range(args.count):
            line = make_line(i, args.length)
            au.reset_input_buffer()
            if mcu:
                mcu.reset_input_buffer()
            au.write(line)

            errors = []
            echo = read_exact(au, len(line), args.timeout)
            if echo != line:
                errors.append("echo " + first_diff(echo, line))

            mosi_want = MCU_TX
            if mcu:
                tx = read_mcu_line(mcu, "TX:", args.timeout)
                if tx is None:
                    errors.append("no 'TX:' line from the Nucleo")
                else:
                    mosi_want = tx

            mosi = read_exact(au, len(mosi_want), args.timeout)
            if mosi != mosi_want:
                errors.append("WRITE " + first_diff(mosi, mosi_want))

            if mcu:
                miso = read_mcu_line(mcu, "RX:", args.timeout)
                if miso is None:
                    errors.append("no 'RX:' line from the Nucleo")
                else:
                    miso_want = line + b"\xff" * (len(miso) - len(line))
                    if miso != miso_want:
                        errors.append("READ " + first_diff(miso, miso_want))

            extra = au.read(au.in_waiting or 0)
            if extra:
                errors.append(f"{len(extra)} unexpected extra bytes")

            if errors:
                fails += 1
                print(f"{i:6d} FAIL: " + "; ".join(errors))
            elif args.verbose:
                print(f"{i:6d} ok: {line[:-1].decode()}")
    except KeyboardInterrupt:
        print("interrupted")
        args.count = i

    print(f"{args.count - fails}/{args.count} lines OK")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
