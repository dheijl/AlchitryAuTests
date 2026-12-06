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

Usage:
  ./loop_test.py -n 100000 -i f100,l8,q1,y64      # 100000 transfers of 256 bytes
  ./loop_test.py -n 0 -i f90,l8,q1,k1,y64         # until Ctrl-C
  ./loop_test.py -n 1000000 --length 196 --seed 7 -i f110,l8,q1,y52
  ./loop_test.py -n 10000 --dump -i f110,l8,q1,y40   # hex of each bad transfer

Things to know:
  - Needs the Au design with the loop opcodes (opcode + 0x10, see
    src/ospi_peripheral.sv) and Nucleo_OSPI_DTR with r<n>.
  - -i takes the same settings as serial_test.py (f, l, q, d, y, k, w; e has
    no effect here). Without -i the Nucleo keeps its current settings.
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
    ap.add_argument("--dump", action="store_true",
                    help="print the bytes read, written and read again (hex) for each error")
    ap.add_argument("--max-errors", type=int, default=100,
                    help="stop after this many bad transfers (default 100; 0 = never)")
    ap.add_argument("-i", "--init", metavar="SETTINGS",
                    help="Nucleo settings to send first, as for serial_test.py, e.g. f100,l8,q1,y64")
    ap.add_argument("--settle", type=float, default=1.0,
                    help="seconds to wait after -i before testing (default 1)")
    args = ap.parse_args()

    if args.count < 0:
        sys.exit("--count must be 0 or more")
    if not 1 <= args.length <= 256 or (LEN_EVEN and args.length % 2):
        sys.exit("--length must be " + ("even, 2..256" if LEN_EVEN else "1..256"))
    if not 0 <= args.seed <= 0xFFFFFFFF:
        sys.exit("--seed must be 0..4294967295")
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
    for cmd in (f"n{args.length}", f"z{args.seed}", f"v{int(args.dump)}", "?"):
        replies += send(mcu, cmd)
    bad = [l for l in replies if "must be" in l]
    if bad:
        sys.exit("Nucleo rejected the loop settings:\n  " + "\n  ".join(bad))
    bus = [l for l in replies if l.startswith("Bus:")]
    loop = [l for l in replies if l.startswith("Loop:")]
    if not bus or not loop:
        sys.exit(f"no 'Bus:'/'Loop:' reply from the Nucleo (is it running {FIRMWARE} with r<n>?)")
    m = re.match(r"Bus: (\d+) line", bus[-1])
    width = int(m.group(1)) if m else 0
    if not init_cmds:
        clk = [l for l in replies if l.startswith("CLK:")]
        for l in clk[-1:] + bus[-1:]:
            print("Nucleo " + l)

    mcu.reset_input_buffer()
    mcu.write(f"r{args.count}\n".encode())

    errors = 0
    stop_sent = False
    end_line = None
    last_rx = time.monotonic()
    nbytes = 2 * args.length            # written + read per transfer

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
            elif line.startswith(("GOT:", "WANT:", "AGAIN:")):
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

    f = end_line.split()
    done, errs = int(f[1]), int(f[2])
    kinds = dict(zip(f[3:11:2], (int(x) for x in f[4:11:2])))
    ms = int(f[f.index("ms") + 1])
    progress(done, errs, ms)
    print()
    detail = ", ".join(f"{k} {v}" for k, v in kinds.items() if v)
    print(f"{done - errs}/{done} transfers OK" + (f" ({detail})" if detail else "")
          + f", {done * args.length:,} bytes each way in {ms / 1000:.1f} s"
          + (", stopped early" if "stopped" in f else ""))
    return 1 if errs else 0


if __name__ == "__main__":
    sys.exit(main())
