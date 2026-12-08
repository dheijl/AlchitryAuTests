#!/usr/bin/env python3
"""Full automatic calibration: all loop_test.py steps in one run, then a verdict.

For each CLK rate (--rates, lowest first), with 8 lines, DQS, k1 and a
continuously running clock (u1):

  1. PRBS read window (c<n>), starting from the fit y = 10500 / f - 54:
     the write calibration reads the Au's status, so reads must work.
  2. Write taps: loop_test.py --wauto (per-line cw<n>, write harvesting at
     each line's edge, cwh<n> replays).
  3. Read y: loop_test.py --auto with those taps (read harvesting, replays).
     If no y is clean for every harvested transfer, the best few
     candidates (fewest bad reads in the replays) each get a random loop
     run (--pick-xfers) and the one with the fewest errors wins: harvest
     counts weigh a rare transfer like a common one, random data doesn't
     (80 MHz, 2026-12-08: the fallback's y79 had 2 errors in 20M at IO1's
     edge).
  4. If y moved more than --y-moved from step 1, steps 2 and 3 once more
     (the write calibration reads its results at that y).
  5. Verification: --verify-loop random loop transfers and --verify-write
     PRBS writes at the final settings, then margin runs (--margin-xfers
     each) at y +-2 (loop) and j +-2 (PRBS writes, i unchanged). A rate
     passes when both verification runs are clean; the margins are only
     reported.

Before the first rate, 1000 loop transfers at 10 MHz check the basics. The
rates go up until one fails (all of them with --keep-going); the result is
the highest rate that passed. Everything is printed and also written to
<outdir>/autocal.log; <outdir>/report.md has the summary and the final -i
line, and the harvest files of each rate (h<f>.txt reads, w<f>.txt writes)
are in <outdir> too.

Usage:
  ./autocal.py                          # 80 MHz only
  ./autocal.py --rates 70,75,80,85      # highest rate that passes
  ./autocal.py --rates 80 --taps j17,i0 # start from these Au taps

Needs the same firmware and Au design as loop_test.py --wauto / --auto. The
Au's taps are only changed by the calibration (and --taps); the Nucleo's
settings are set per rate. Ctrl-C stops the current step; a second one quits.
"""

import argparse
import json
import os
import sys
import time
import types

import serial

import loop_test as lt
from serial_test import find_port, nucleo_init, parse_init

VERIFY_SEED_BASE = 0x6A09E667        # verification seeds: not the harvest runs' seeds
PICK_CANDIDATES = 3                  # fallback: candidates checked with random data


class Tee:
    """Write to the terminal and to the log file."""

    def __init__(self, *streams):
        self.streams = streams

    def write(self, s):
        for st in self.streams:
            st.write(s)
        return len(s)

    def flush(self):
        for st in self.streams:
            st.flush()


def fit_y(f):
    """Starting y from the DQS fit (README, "Choosing y"), clamped."""
    return min(max(round(10500 / f - 54), 1), 128)


class Nucleo:
    def __init__(self, port, length):
        self.mcu = serial.Serial(port, 115200, timeout=1)
        self.mcu.reset_input_buffer()
        self.length = length
        self.width = 8

    def setup(self, settings, settle=0.5):
        """Nucleo settings (-i form), then the loop settings; returns the bus width."""
        nucleo_init(self.mcu, parse_init(settings), settle)
        replies = []
        for cmd in (f"n{self.length}", "o0", "v0", "m0", "?"):
            replies += lt.send(self.mcu, cmd)
        bus = [l for l in replies if l.startswith("Bus:")]
        if not bus:
            sys.exit("no 'Bus:' reply from the Nucleo")
        self.width = int(bus[-1].split()[1])
        return self.width

    def run(self, mode, count, seed, max_errors=0):
        """count transfers of mode ('loop', 'write', 'read') with seed;
        returns (done, errors, kinds)."""
        lt.send(self.mcu, f"m{lt.MODES[mode]}")
        lt.send(self.mcu, f"z{seed}")
        nbytes = (2 if mode == "loop" else 1) * self.length
        done, errs, kinds, _, _ = lt.run_transfers(self.mcu, count, max_errors, nbytes,
                                                   self.width)
        lt.send(self.mcu, "m0")
        return done, errs, kinds

    def cmd(self, c):
        return lt.send(self.mcu, c)


def rate_str(done, errs):
    if not done:
        return "not run"
    return f"{errs}/{done:,}" + (f" ({errs / done:.1e})" if errs else " clean")


def settings(f, y, taps):
    return f"f{f},l8,q1,k1,y{y},u1" + (f",{taps}" if taps else "")


def calibrate_rate(nuc, f, a, out, taps):
    """Steps 1-5 for one rate. Returns the result dict."""
    res = {"f": f, "pass": False, "steps": []}
    t0 = time.monotonic()

    def step(msg):
        print(f"\n######## {f} MHz: {msg}")
        res["steps"].append(msg)

    y0 = fit_y(f)
    step(f"PRBS read window from y{y0}")
    nuc.setup(settings(f, y0, taps))
    y1 = lt.calibrate(nuc.mcu, a.read_cal)
    if y1 is None:
        res["fail"] = "no clean y in the PRBS read sweep"
        return res
    res["y_prbs"] = y1

    y = y1
    for attempt in (1, 2):
        largs = types.SimpleNamespace(
            calibrate=a.read_cal, wcalibrate=a.write_cal, length=a.length,
            init=settings(f, y, taps), save=os.path.join(out, f"h{f}.txt"),
            wsave=os.path.join(out, f"w{f}.txt"), auto_xfers=a.auto_xfers,
            auto_reads=a.auto_reads, auto_repeats=a.auto_repeats,
            wauto_xfers=a.wauto_xfers, wauto_writes=a.wauto_writes,
            mode="loop", seed=1)
        step(f"write taps (--wauto), pass {attempt}")
        winfo = {}
        opts = lt.wauto_calibrate(nuc.mcu, largs, nuc.width, [], winfo)
        if opts is None:
            res["fail"] = "no clean write taps"
            return res
        taps = opts
        res["write"] = {"taps": opts, "harvested": winfo.get("harvested"),
                        "windows": {f"IO{k}": lt.fmt_run(w, "s") for k, w in winfo.get("clean", {}).items()}}
        largs.init = settings(f, y, taps)
        step(f"read y (--auto), pass {attempt}")
        rinfo = {}
        y_new = lt.auto_calibrate(nuc.mcu, largs, nuc.width, [], rinfo)
        lt.send(nuc.mcu, "z1")
        if y_new is None:
            res["fail"] = "no usable y after read harvesting"
            return res
        res["read"] = {"prbs": lt.fmt_run(rinfo.get("prbs")),
                       "clean": lt.fmt_run(rinfo.get("clean")),
                       "harvested": rinfo.get("harvested"), "y_auto": y_new}
        if rinfo.get("clean") is None:
            # no y clean for every harvested transfer: random data decides
            cands = [v for v, _ in rinfo.get("ranking", [])][:PICK_CANDIDATES] or [y_new]
            step("no clean y: candidates " + ", ".join(f"y{v}" for v in cands)
                 + f" with {a.pick_xfers:,} random loop transfers each")
            picks = []
            for n, v in enumerate(cands):
                nuc.cmd(f"y{v}")
                done, errs, _ = nuc.run("loop", a.pick_xfers, VERIFY_SEED_BASE + 100 + n, 100)
                picks.append((errs / max(done, 1), n, v))
                print(f"   y{v}: {rate_str(done, errs)}")
            y_new = min(picks)[2]
            res["read"]["picks"] = {f"y{v}": r for r, _, v in picks}
            res["read"]["not_clean"] = True
        nuc.cmd(f"y{y_new}")
        moved = abs(y_new - y)
        y = y_new
        if attempt == 1 and moved > a.y_moved:
            print(f"y moved by {moved} (> {a.y_moved}): write taps again at y{y}")
            continue
        break
    res["y"] = y
    res["taps"] = taps
    res["init"] = settings(f, y, taps)

    step(f"verification: {a.verify_loop:,} loop transfers, {a.verify_write:,} PRBS writes")
    nuc.setup(res["init"])
    v = {}
    d, e, _ = nuc.run("loop", a.verify_loop, VERIFY_SEED_BASE, 0)
    v["loop"] = (d, e)
    d, e, _ = nuc.run("write", a.verify_write, VERIFY_SEED_BASE + 1, 0)
    v["write"] = (d, e)
    res["verify"] = {k: rate_str(*x) for k, x in v.items()}
    res["pass"] = all(d == want and e == 0 for (d, e), want in
                      ((v["loop"], a.verify_loop), (v["write"], a.verify_write)))

    if a.margin_xfers:
        step(f"margins: y +-2 (loop), j +-2 (PRBS writes), {a.margin_xfers:,} each")
        m = {}
        for dy in (-2, 2):
            if 1 <= y + dy <= 128:
                nuc.cmd(f"y{y + dy}")
                d, e, _ = nuc.run("loop", a.margin_xfers, VERIFY_SEED_BASE + 10 + dy, 100)
                m[f"y{y + dy}"] = rate_str(d, e)
        nuc.cmd(f"y{y}")
        j = int(next(x for x in taps.split(",") if x.startswith("j"))[1:])
        for dj in (-2, 2):
            if 0 <= j + dj <= 31:
                nuc.cmd(f"j{j + dj}")
                d, e, _ = nuc.run("write", a.margin_xfers, VERIFY_SEED_BASE + 20 + dj, 100)
                m[f"j{j + dj}"] = rate_str(d, e)
        nuc.cmd(f"j{j}")
        res["margins"] = m
    res["minutes"] = round((time.monotonic() - t0) / 60, 1)
    return res


def report(results, best, out, a):
    lines = ["# Automatic calibration", "",
             f"{time.strftime('%Y-%m-%d %H:%M')}, rates {a.rates}, {a.length} bytes per transfer", ""]
    if best:
        lines += [f"**Result: {best['f']} MHz, `-i {best['init']}`**", ""]
    else:
        lines += ["**No rate passed.**", ""]
    lines += ["| CLK | result | y (PRBS / clean in all / set) | write taps | verification | margins | min |",
              "| --- | ------ | ----------------------------- | ---------- | ------------ | ------- | --- |"]
    for r in results:
        rd = r.get("read", {})
        ys = (f"{rd.get('prbs', '-')} / {rd.get('clean', '-')} / y{r['y']}" if "y" in r
              else "-") + (" (not clean, random data picked)" if rd.get("not_clean") else "")
        ver = ", ".join(f"{k} {v}" for k, v in r.get("verify", {}).items()) or "-"
        mar = ", ".join(f"{k} {v}" for k, v in r.get("margins", {}).items()) or "-"
        verdict = "pass" if r["pass"] else "fail: " + r.get("fail", "verification")
        lines.append(f"| {r['f']} MHz | {verdict} | {ys} | `{r.get('taps', '-')}` | {ver} | {mar} | {r.get('minutes', '-')} |")
    lines += ["", "Write windows per line (clean in all):", ""]
    for r in results:
        w = r.get("write", {}).get("windows")
        if w:
            lines.append(f"- {r['f']} MHz: " + ", ".join(f"{k} {v}" for k, v in w.items()))
    text = "\n".join(lines) + "\n"
    with open(os.path.join(out, "report.md"), "w") as fh:
        fh.write(text)
    with open(os.path.join(out, "results.json"), "w") as fh:
        json.dump(results, fh, indent=1, default=str)
    print("\n" + text)


def main():
    ap = argparse.ArgumentParser(description=(__doc__ or "").split("\n")[0])
    ap.add_argument("--nucleo", metavar="PORT", default="auto",
                    help="Nucleo ST-LINK VCP port (default: auto-detect)")
    ap.add_argument("--rates", default="80",
                    help="CLK rates in MHz, comma separated (default 80); tried lowest first")
    ap.add_argument("--keep-going", action="store_true",
                    help="try every rate, also after one failed")
    ap.add_argument("--taps", default="",
                    help="Au taps to start from, -i form (e.g. j17,i0); default: leave them")
    ap.add_argument("--outdir", help="directory for log, report and harvest files (default autocal_<date>_<time>)")
    ap.add_argument("--length", type=int, default=256, help="bytes per transfer (default 256)")
    ap.add_argument("--read-cal", type=int, default=5000, help="PRBS reads per y (default 5000)")
    ap.add_argument("--write-cal", type=int, default=10000, help="PRBS writes per s (default 10000)")
    ap.add_argument("--auto-xfers", type=int, default=2000000, help="as loop_test.py (default 2000000)")
    ap.add_argument("--auto-reads", type=int, default=2000, help="as loop_test.py (default 2000)")
    ap.add_argument("--auto-repeats", type=int, default=3, help="as loop_test.py (default 3)")
    ap.add_argument("--wauto-xfers", type=int, default=1000000, help="as loop_test.py (default 1000000)")
    ap.add_argument("--wauto-writes", type=int, default=200, help="as loop_test.py (default 200)")
    ap.add_argument("--pick-xfers", type=int, default=5000000,
                    help="random loop transfers per candidate y when no y is clean (default 5000000)")
    ap.add_argument("--y-moved", type=int, default=6,
                    help="redo the write taps once if y moved more than this (default 6)")
    ap.add_argument("--verify-loop", type=int, default=20000000, help="verification loop transfers (default 20000000)")
    ap.add_argument("--verify-write", type=int, default=5000000, help="verification PRBS writes (default 5000000)")
    ap.add_argument("--margin-xfers", type=int, default=1000000, help="transfers per margin run, 0 = none (default 1000000)")
    a = ap.parse_args()

    try:
        rates = sorted({int(x) for x in a.rates.split(",") if x.strip()})
    except ValueError:
        sys.exit("--rates: whole MHz, comma separated")
    if not rates or any(not 10 <= f <= 140 for f in rates):
        sys.exit("--rates must be 10..140 MHz")
    if a.length % 2 or not 2 <= a.length <= 256:
        sys.exit("--length must be even, 2..256")
    if a.taps:
        try:
            parse_init(a.taps)
        except ValueError as e:
            sys.exit(f"--taps: {e}")
    out = a.outdir or time.strftime("autocal_%Y%m%d_%H%M%S")
    os.makedirs(out, exist_ok=True)
    with open(os.path.join(out, "autocal.log"), "a") as log:
        sys.stdout = Tee(sys.__stdout__, log)
        try:
            return run(a, rates, out)
        finally:
            sys.stdout = sys.__stdout__


def run(a, rates, out):
    """Everything after the options: basics, the rates, the report."""
    print(f"autocal {time.strftime('%Y-%m-%d %H:%M:%S')}: rates {rates}, output in {out}/")

    port = a.nucleo if a.nucleo != "auto" else find_port(
        "/dev/serial/by-id/*STMicroelectronics_STLINK*", "ST-LINK VCP port")
    nuc = Nucleo(port, a.length)

    print("\n######## basics: 1000 loop transfers at 10 MHz")
    nuc.setup("f10,l8,q1,k1,y64,u1" + (f",{a.taps}" if a.taps else ""))
    d, e, _ = nuc.run("loop", 1000, 1, 10)
    if e or d != 1000:
        sys.exit(f"10 MHz not clean ({rate_str(d, e)}): check wiring, bitstreams and bring-up first")

    results = []
    taps = a.taps
    for f in rates:
        try:
            r = calibrate_rate(nuc, f, a, out, taps)
        except SystemExit as ex:       # loop_test's helpers exit on hard errors
            r = {"f": f, "pass": False, "fail": f"stopped: {ex}"}
        results.append(r)
        print(f"\n######## {f} MHz: " + ("PASS" if r["pass"] else "FAIL (" + r.get("fail", "verification") + ")"))
        if r.get("taps"):
            taps = r["taps"]           # the next rate starts from these
        if not r["pass"] and not a.keep_going:
            break
    passed = [r for r in results if r["pass"]]
    best = max(passed, key=lambda r: r["f"]) if passed else None
    if best:
        nuc.setup(best["init"])
        print(f"Nucleo and Au left at the result: {best['init']}")
    report(results, best, out, a)
    return 0 if best else 1


if __name__ == "__main__":
    sys.exit(main())
