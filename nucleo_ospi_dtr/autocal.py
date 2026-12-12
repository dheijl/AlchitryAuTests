#!/usr/bin/env python3
"""Full automatic calibration: all loop_test.py steps in one run, then a verdict.

For each CLK rate (--rates, lowest first), with 8 lines, DQS, k1 and the
FIFO access of --access (default u3 = MDMA with b2,x32,a2, CPU quiet during
the data phase: CLK runs continuously in both directions up to 90 MHz, also
at 4096 bytes; u2 = the same MDMA, but the CPU polls SR all the time for the
stall counters, which itself costs ~2 % stalls at 90 MHz; u1 = 32-bit CPU
access, as in the 2026-12-08 runs, stalls CLK on longer transfers):

  1. PRBS read window (c<n>), starting from the fit y = 10500 / f - 54:
     the write calibration reads the Au's status, so reads must work.
  2. Write taps: loop_test.py --wauto (per-line cw<n>, write harvesting at
     each line's edge, cwh<n> replays).
  3. Read y: loop_test.py --auto with those taps (read harvesting, replays;
     the --harvest files' transfers are replayed too).
     If no y is clean for every harvested transfer, the best few
     candidates (fewest bad reads in the replays) each get a random loop
     run (--pick-xfers) and the one with the fewest errors wins: harvest
     counts weigh a rare transfer like a common one, random data doesn't
     (80 MHz, 2026-12-08: the fallback's y79 had 2 errors in 20M at IO1's
     edge). A tie (0 errors each, as y80/y81 at 80 MHz in the first run)
     goes to the side away from the worse edge: the y just outside the
     tied ones get a random run too.
  4. If y moved more than --y-moved from step 1, steps 2 and 3 once more
     (the write calibration reads its results at that y).
  5. Verification: --verify-loop random loop transfers and --verify-write
     PRBS writes at the final settings, then margin runs (--margin-xfers
     each) at y +-2 (loop) and j +-2 (PRBS writes, i unchanged). A rate
     passes when both verification runs are clean; the margins are only
     reported.

Every bad transfer of the random runs (picks, verification, margins) is
listed (the first 100 per run) in report.md and results.json with a
loop_test.py --only command
that replays it, and appended to the rate's harvest file (h<f>.txt for
loop errors, w<f>.txt for PRBS write errors), so a later
loop_test.py --auto --harvest h<f>.txt (or --wauto --wharvest w<f>.txt)
calibrates with it.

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
  ./autocal.py --rates 75,80 --harvest h_known.txt   # with known bad transfers
  ./autocal.py --rates 80 --access u1   # old CPU FIFO access, for comparison
  ./autocal.py --rates 80 --access u2   # MDMA with SR polling (the 2026-12-09 run)
  ./autocal.py --data sdr-shift --k 2 --rates 100,120,140 --keep-going   # SDR data

Options (step numbers as above; all counts are transfers, so with a larger
--length each one moves more data: for 4096 bytes divide the run counts
by 16 to keep the bytes and roughly the time of a 256-byte run, see the
Au README "Calibration with 4 KB transfers"):

  Where, what, how
  --nucleo PORT       the Nucleo's ST-LINK serial port, e.g. /dev/ttyACM0
                      (default auto: the only /dev/serial/by-id/ entry
                      with STMicroelectronics_STLINK in its name)
  --rates LIST        CLK rates in whole MHz, comma separated, e.g.
                      75,80,90 (10..140, default 80). Done lowest first;
                      the result is the highest that passed
  --keep-going        calibrate every rate in --rates, also after one
                      failed (default: stop at the first failure)
  --access u1|u2|u3   how the Nucleo moves the data phase (see the top):
                      u3 (default), u2 or u1
  --length N          bytes per transfer, even, 2..4096 (default 256);
                      used everywhere: calibration, harvesting,
                      verification. The --harvest files must have the same
                      length
  --taps LIST         Au input delay taps to start from, in -i form, e.g.
                      j17,i0 or j16,i0:1,i4:a (default: keep what the Au
                      has). Step 2 sets them anyway; this only matters for
                      step 1 and the 10 MHz check
  --harvest FILE      bad read transfers from an earlier run
                      (loop_test.py --save format: h_known.txt, or a run's
                      h<f>.txt), replayed by every step 3 next to the
                      newly harvested ones. Can be given more than once
  --outdir DIR        where autocal.log, report.md, results.json and the
                      harvest files go (default autocal_<date>_<time>)

  Step 1: read window
  --read-cal N        PRBS reads per y value in the read window sweep,
                      y1..y128 (c<n>; default 5000)

  Step 2: write taps (loop_test.py --wauto)
  --write-cal N       PRBS writes per skew value s = data tap - CLK tap,
                      s-31..s31, in the per-line write window sweep
                      (cw<n>; default 10000)
  --wauto-xfers N     PRBS writes per harvest run at most: each round runs
                      random writes with every line just outside its
                      window and collects the ones that fail (default
                      1,000,000)
  --wauto-writes N    in the final replays: writes of each harvested
                      transfer per s value (default 200)

  Step 3: read y (loop_test.py --auto)
  --auto-xfers N      random loop transfers per harvest run at most, at a
                      y just outside the window edge (default 2,000,000)
  --auto-reads N      in the final replays: reads of each harvested
                      transfer per y value (default 2000). The replays'
                      time grows with this times the number of harvested
                      transfers times --length
  --auto-repeats R    number of final replays, in step 2 and in step 3: a
                      y (step 3) or s (step 2) only counts as clean when it
                      is clean in all R (default 3)
  --pick-xfers N      random loop transfers per candidate y, only when no
                      y was clean for every harvested transfer (default
                      5,000,000)

  Step 4
  --y-moved N         redo steps 2 and 3 once when the final y differs
                      more than N from step 1's (default 6)

  Step 5: verification (decides pass / fail) and margins (reported only)
  --verify-loop N     random loop transfers at the final settings
                      (default 20,000,000); must be clean
  --verify-write N    PRBS writes at the final settings (default
                      5,000,000); must be clean
  --margin-xfers N    transfers per margin run, at y-2, y+2 (loop) and
                      j-2, j+2 (PRBS writes); 0 = no margin runs
                      (default 1,000,000)

Needs the same firmware and Au design as loop_test.py --wauto / --auto. The
Au's taps are only changed by the calibration (and --taps); the Nucleo's
settings are set per rate. Ctrl-C stops the current step; a second one quits.
"""

import argparse
import json
import os
import re
import sys
import time
import types

import serial

import loop_test as lt
from serial_test import find_port, nucleo_init, parse_init

VERIFY_SEED_BASE = 0x6A09E667        # verification seeds: not the harvest runs' seeds
PICK_CANDIDATES = 3                  # fallback: candidates checked with random data
ERRORS_SHOWN = 5                     # report.md: bad transfers shown per run
ERRORS_KEPT = 100                    # bad transfers kept (results.json, harvest files) per run
ACCESS = {                           # --access -> Nucleo settings (set explicitly: they
    "u1": "u1",                      # persist on the Nucleo between runs)
    "u2": "u2,b2,x32,a2",
    "u3": "u3,b2,x32,a2",
}
ACCESS_NOW = ACCESS["u3"]            # set by main from --access
DATA = {                             # --data -> Nucleo settings (s<n> persists too, so
    "dtr": "s0,q1",                  # always sent; SDR reads never use DQS: q0)
    "sdr": "s1,q0",
    "sdr-shift": "s2,q0",
}
DATA_NOW = DATA["dtr"]               # set by main from --data
K_NOW = 1                            # delay block tap, from --k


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

    def run(self, mode, count, seed, max_errors=0, errors=None):
        """count transfers of mode ('loop', 'write', 'read') with seed;
        returns (done, errors, kinds). errors (a list), if given, gets a
        dict per bad transfer: mode, seed, idx, kind, line (the ERR line)."""
        lt.send(self.mcu, f"m{lt.MODES[mode]}")
        lt.send(self.mcu, f"z{seed}")
        nbytes = (2 if mode == "loop" else 1) * self.length
        lines = []
        done, errs, kinds, _, _ = lt.run_transfers(self.mcu, count, max_errors, nbytes,
                                                   self.width, err_lines=lines)
        lt.send(self.mcu, "m0")
        if errors is not None:
            for line in lines:
                k = re.match(r"ERR (\d+) (\w+):", line)
                if k:
                    errors.append({"mode": mode, "seed": seed, "idx": int(k.group(1)),
                                   "kind": k.group(2), "line": line.strip()})
        return done, errs, kinds

    def cmd(self, c):
        return lt.send(self.mcu, c)


def rate_str(done, errs):
    if not done:
        return "not run"
    return f"{errs}/{done:,}" + (f" ({errs / done:.1e})" if errs else " clean")


def settings(f, y, taps):
    return f"f{f},{DATA_NOW},l8,k{K_NOW},y{y},{ACCESS_NOW}" + (f",{taps}" if taps else "")


def taps_of(init):
    """The Au tap items (j<n>, i<n>[:<mask>]) of an -i string."""
    return ",".join(x for x in init.split(",") if x[:1] in ("i", "j"))


def calibrate_rate(nuc, f, a, out, taps):
    """Steps 1-5 for one rate. Returns the result dict."""
    res = {"f": f, "pass": False, "steps": []}
    errors = Errors(f, a, out, res)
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
        y_new = lt.auto_calibrate(nuc.mcu, largs, nuc.width, a.known, rinfo)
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
            y_new = pick_y(nuc, f, a, res, cands, taps, errors)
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
    d, e, _ = nuc.run("loop", a.verify_loop, VERIFY_SEED_BASE, 0,
                      errors.at("verify", res["init"]))
    v["loop"] = (d, e)
    d, e, _ = nuc.run("write", a.verify_write, VERIFY_SEED_BASE + 1, 0,
                      errors.at("verify", res["init"]))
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
                d, e, _ = nuc.run("loop", a.margin_xfers, VERIFY_SEED_BASE + 10 + dy, 100,
                                  errors.at(f"margin y{y + dy}", settings(f, y + dy, taps)))
                m[f"y{y + dy}"] = rate_str(d, e)
        nuc.cmd(f"y{y}")
        j = int(next(x for x in taps.split(",") if x.startswith("j"))[1:])
        for dj in (-2, 2):
            if 0 <= j + dj <= 31:
                nuc.cmd(f"j{j + dj}")
                d, e, _ = nuc.run("write", a.margin_xfers, VERIFY_SEED_BASE + 20 + dj, 100,
                                  errors.at(f"margin j{j + dj}",
                                            settings(f, y, re.sub(r"(^|,)j\d+", rf"\1j{j + dj}", taps))))
                m[f"j{j + dj}"] = rate_str(d, e)
        nuc.cmd(f"j{j}")
        res["margins"] = m
    res["minutes"] = round((time.monotonic() - t0) / 60, 1)
    return res


class Errors:
    """The bad transfers of the random runs (candidate picks, verification,
    margins): kept for the report and results.json, and appended to the
    rate's harvest files (loop errors to h<f>.txt, PRBS write errors to
    w<f>.txt, tagged with the run) so loop_test.py --harvest / --wharvest
    can replay them."""

    def __init__(self, f, a, out, res):
        self.f, self.a, self.out = f, a, out
        self.list = res.setdefault("errors", [])

    def at(self, run, init):
        """A list for Nucleo.run's errors; noted once the run is over."""
        return _ErrSink(self, run, init)

    def note(self, run, init, e):
        mode = "--mode write " if e["mode"] == "write" else ""
        e = dict(e, run=run, init=init,
                 replay=f"./loop_test.py -i {init} {mode}--seed {e['seed']} --only {e['idx']}"
                        f" --length {self.a.length} -n 100000 --dump")
        self.list.append(e)
        m = re.search(r"(^|,)(y\d+)", init)
        y = m.group(2) if m else "y?"   # settings() always has a y<n>
        if e["mode"] == "loop":
            name, line = f"h{self.f}.txt", f"loop {e['seed']} {self.a.length} {e['idx']} {e['kind']} {y}"
        else:
            name, line = (f"w{self.f}.txt",
                          f"prbs {e['seed']} {self.a.length} {e['idx']} WRITE {taps_of(init)}")
        with open(os.path.join(self.out, name), "a") as fh:
            fh.write(f"{line}  # {run}\n")


class _ErrSink(list):
    def __init__(self, errors, run, init):
        super().__init__()
        self.errors, self.run, self.init = errors, run, init

    def append(self, e):
        super().append(e)
        if len(self) <= ERRORS_KEPT:            # the verification runs have no error limit
            self.errors.note(self.run, self.init, e)


def pick_y(nuc, f, a, res, cands, taps, errors):
    """No y clean for every harvested transfer: a random loop run
    (--pick-xfers) per candidate, fewest errors wins. A tie (usually 0
    errors each) goes to the candidate farthest from the worse edge: the two
    y just outside the tied ones get a random run too, and the tied
    candidate on the other side wins (equal there too: --auto's order, i.e.
    fewest bad reads, then the middle of the PRBS window)."""
    rates = {}

    def measure(v, n):
        nuc.cmd(f"y{v}")
        done, errs, _ = nuc.run("loop", a.pick_xfers, VERIFY_SEED_BASE + 100 + n, 100,
                                errors.at(f"pick y{v}", settings(f, v, taps)))
        rates[v] = errs / max(done, 1)
        print(f"   y{v}: {rate_str(done, errs)}")

    for n, v in enumerate(cands):
        measure(v, n)
    best = min(rates[v] for v in cands)
    tied = [v for v in cands if rates[v] == best]     # --auto's order
    y = tied[0]
    res["read"]["picks"] = {f"y{v}": rates[v] for v in cands}
    if len(tied) > 1:
        lo, hi = min(tied) - 1, max(tied) + 1
        print(f"   tie: {', '.join(f'y{v}' for v in tied)}; random runs just outside, at y{lo} and y{hi}")
        for n, v in enumerate((lo, hi)):
            if v not in rates and 1 <= v <= 128:
                measure(v, len(cands) + n)
        r_lo, r_hi = rates.get(lo, 1.0), rates.get(hi, 1.0)
        res["read"]["tie"] = {f"y{lo}": r_lo, f"y{hi}": r_hi}
        if r_lo > r_hi:
            y, why = max(tied), f"y{lo} is worse than y{hi}: away from the early edge"
        elif r_hi > r_lo:
            y, why = min(tied), f"y{hi} is worse than y{lo}: away from the late edge"
        else:
            why = f"y{lo} and y{hi} equal: --auto's order"
        res["read"]["tie_break"] = f"y{y} ({why})"
        print(f"   tie-break: y{y} ({why})")
    return y


def report(results, best, out, a):
    lines = ["# Automatic calibration", "",
             f"{time.strftime('%Y-%m-%d %H:%M')}, rates {a.rates}, {a.length} bytes per transfer,"
             f" data {a.data}, k{a.k}, access {a.access} ({ACCESS[a.access]})"
             + (f", {len(a.known)} known bad transfers from {', '.join(a.harvest)}" if a.known else ""),
             ""]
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
    for r in results:
        if r.get("read", {}).get("tie_break"):
            lines += ["", f"{r['f']} MHz tie-break between the random-data candidates: "
                      + r["read"]["tie_break"]]
    errs = [(r["f"], e) for r in results for e in r.get("errors", [])]
    if errs:
        lines += ["", "Bad transfers in the random runs (also appended to h<f>.txt / w<f>.txt):", ""]
        shown = {}
        for f, e in errs:
            shown[(f, e["run"])] = shown.get((f, e["run"]), 0) + 1
            if shown[(f, e["run"])] > ERRORS_SHOWN:
                continue
            lines += [f"- {f} MHz, {e['run']}: `{e['line']}`",
                      f"  replay: `{e['replay']}`"]
        for (f, run), n in shown.items():
            if n > ERRORS_SHOWN:
                lines.append(f"- {f} MHz, {run}: {n - ERRORS_SHOWN} more (results.json)")
    text = "\n".join(lines) + "\n"
    with open(os.path.join(out, "report.md"), "w") as fh:
        fh.write(text)
    with open(os.path.join(out, "results.json"), "w") as fh:
        json.dump(results, fh, indent=1, default=str)
    print("\n" + text)


def main():
    ap = argparse.ArgumentParser(description=(__doc__ or "").split("\n")[0],
                                 epilog="The steps and every option in more detail: the top of autocal.py.")
    ap.add_argument("--nucleo", metavar="PORT", default="auto",
                    help="Nucleo ST-LINK serial port, e.g. /dev/ttyACM0 (default auto: the STLINK entry in /dev/serial/by-id)")
    ap.add_argument("--rates", metavar="LIST", default="80",
                    help="CLK rates in whole MHz, comma separated, 10..140 (default 80); done lowest first,"
                         " the result is the highest that passed")
    ap.add_argument("--keep-going", action="store_true",
                    help="calibrate every rate, also after one failed (default: stop at the first failure)")
    ap.add_argument("--harvest", metavar="FILE", action="append", default=[],
                    help="read transfers known to be bad (loop_test.py --save format, e.g. h_known.txt"
                         " or an earlier run's h<f>.txt), replayed by every --auto step;"
                         " may be given more than once")
    ap.add_argument("--taps", metavar="LIST", default="",
                    help="Au input delay taps to start from, -i form (e.g. j17,i0 or j16,i0:1,i4:a);"
                         " default: keep what the Au has. Step 2 sets them anyway")
    ap.add_argument("--access", choices=sorted(ACCESS), default="u3",
                    help="FIFO access: u3 = MDMA with " + ACCESS["u3"] + " (default, continuous CLK, CPU quiet),"
                         " u2 = the same with SR polling (the 2026-12-09 run; ~2 %% stalls at 90 MHz),"
                         " u1 = 32-bit CPU access (the 2026-12-08 runs)")
    ap.add_argument("--data", choices=list(DATA), default="dtr",
                    help="data mode: dtr (default), sdr, or sdr-shift (SDR with the OCTOSPI's sample shift);"
                         " SDR needs the Au bitstream of 2026-12-11 or later, and its own calibration"
                         " (other y and taps than DTR)")
    ap.add_argument("--k", metavar="K", type=int, default=1, choices=range(1, 13),
                    help="delay block tap 1..12 (default 1): the y sweep covers about k times the delay of k1;"
                         " SDR with sample shift needs more than k1 gives from about 110 MHz")
    ap.add_argument("--outdir", metavar="DIR", help="directory for log, report and harvest files (default autocal_<date>_<time>)")
    ap.add_argument("--length", metavar="N", type=int, default=256,
                    help="bytes per transfer, even, 2..4096 (default 256; above 256 needs the Au's 4 KB loop buffer,"
                         " 2026-12-09). The counts below are transfers: at 4096 divide them by 16 for the same bytes")
    ap.add_argument("--read-cal", metavar="N", type=int, default=5000,
                    help="step 1: PRBS reads per y value in the read window sweep y1..y128 (default 5000)")
    ap.add_argument("--write-cal", metavar="N", type=int, default=10000,
                    help="step 2: PRBS writes per skew value s-31..s31 in the per-line write window sweep (default 10000)")
    ap.add_argument("--auto-xfers", metavar="N", type=int, default=2000000,
                    help="step 3: random loop transfers per read harvest run at most (default 2000000)")
    ap.add_argument("--auto-reads", metavar="N", type=int, default=2000,
                    help="step 3: reads of each harvested transfer per y in the final replays (default 2000)")
    ap.add_argument("--auto-repeats", metavar="R", type=int, default=3,
                    help="steps 2 and 3: final replays; a y or s counts as clean only if clean in all R (default 3)")
    ap.add_argument("--wauto-xfers", metavar="N", type=int, default=1000000,
                    help="step 2: PRBS writes per write harvest run at most (default 1000000)")
    ap.add_argument("--wauto-writes", metavar="N", type=int, default=200,
                    help="step 2: writes of each harvested transfer per s in the final replays (default 200)")
    ap.add_argument("--pick-xfers", metavar="N", type=int, default=5000000,
                    help="step 3: random loop transfers per candidate y, only when no y is clean (default 5000000)")
    ap.add_argument("--y-moved", metavar="N", type=int, default=6,
                    help="step 4: redo steps 2 and 3 once if the final y differs more than N from step 1's (default 6)")
    ap.add_argument("--verify-loop", metavar="N", type=int, default=20000000,
                    help="step 5: random loop transfers at the final settings, must be clean (default 20000000)")
    ap.add_argument("--verify-write", metavar="N", type=int, default=5000000,
                    help="step 5: PRBS writes at the final settings, must be clean (default 5000000)")
    ap.add_argument("--margin-xfers", metavar="N", type=int, default=1000000,
                    help="step 5: transfers per margin run at y-2, y+2 (loop) and j-2, j+2 (PRBS writes),"
                         " reported only; 0 = none (default 1000000)")
    a = ap.parse_args()
    global ACCESS_NOW, DATA_NOW, K_NOW
    ACCESS_NOW = ACCESS[a.access]
    DATA_NOW = DATA[a.data]
    K_NOW = a.k

    try:
        rates = sorted({int(x) for x in a.rates.split(",") if x.strip()})
    except ValueError:
        sys.exit("--rates: whole MHz, comma separated")
    if not rates or any(not 10 <= f <= 140 for f in rates):
        sys.exit("--rates must be 10..140 MHz")
    if a.length % 2 or not 2 <= a.length <= 4096:
        sys.exit("--length must be even, 2..4096")
    if a.taps:
        try:
            parse_init(a.taps)
        except ValueError as e:
            sys.exit(f"--taps: {e}")
    a.known = []
    if a.harvest:
        a.known, hlen = lt.load_harvest(a.harvest)
        if hlen != a.length:
            sys.exit(f"--harvest: the transfers are {hlen} bytes, --length is {a.length}")
        if len(a.known) > lt.HARV_MAX // 2:
            sys.exit(f"--harvest: {len(a.known)} transfers; at most {lt.HARV_MAX // 2},"
                     " so harvesting has room left")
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
    print(f"autocal {time.strftime('%Y-%m-%d %H:%M:%S')}: rates {rates}, data {a.data}, k{a.k}, access {ACCESS_NOW},"
          f" output in {out}/")
    if a.known:
        print(f"known bad transfers: {len(a.known)} from {', '.join(a.harvest)}, replayed by --auto")

    port = a.nucleo if a.nucleo != "auto" else find_port(
        "/dev/serial/by-id/*STMicroelectronics_STLINK*", "ST-LINK VCP port")
    nuc = Nucleo(port, a.length)

    print("\n######## basics: 1000 loop transfers at 10 MHz")
    nuc.setup(settings(10, 64, a.taps))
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
