# Octal SPI DTR between the Au and a NUCLEO-H723ZG

The DTR (double transfer rate) follow-up to [`../nucleo_ospi`](../nucleo_ospi),
which runs octal SDR reliably at 110 MHz (110 MB/s). Here the data moves on
both CLK edges, so 8 lines carry 2 bytes per cycle. DQS (a read strobe from
the Au) is optional. The NUCLEO-H723ZG runs the Nucleo_OSPI_DTR firmware
(PlatformIO project next to Nucleo_OSPI).

The serial side and the test sequence are the same as in `../nucleo_ospi`:
a line typed (or sent by `serial_test.py`) raises DRQ, the Nucleo reads it
back (196 bytes: the line, then 0xFF filler) and writes its "quick brown fox"
text, which the Au echoes to the serial port.

![NUCLEO-H723ZG wired to the Alchitry Au](docs/nucleo_ospi_dtr.jpg)

The test setup: the NUCLEO-H723ZG (left) wired to the Alchitry Au with a
Br breakout board on top (right), jumper wires for the signals and several
GND wires. "What this means in practice" at the end covers what wiring
like this does at 100+ MHz.

Why DTR without DQS first, and DQS as an option: see "Why no DQS yet" in
`../nucleo_ospi/README.md`.

## Wiring

The same as `../nucleo_ospi` (all Au pins in bank 14, IO2 on the Nucleo's
PF7), plus DQS:

| Signal | Au Br pin | FPGA pin | Nucleo pin | Nucleo header        |
| ------ | --------- | -------- | ---------- | -------------------- |
| CLK    | C45       | N11      | PF10       | CN9-11               |
| NCS    | A2        | T8       | PG6        | CN10-13              |
| DRQ    | A8        | R8       | PE14       | CN10-8               |
| IO0    | A6        | R5       | PD11       | CN10-23              |
| IO1    | A9        | P8       | PD12       | CN10-21              |
| IO2    | A3        | T7       | PF7        | CN9-26               |
| IO3    | A5        | T5       | PD13       | CN10-19              |
| IO4    | C42       | N13      | PE7        | CN10-20              |
| IO5    | C43       | P13      | PE8        | CN10-18              |
| IO6    | C48       | P10      | PE9        | CN10-4               |
| IO7    | C49       | P11      | PE10       | CN10-24              |
| DQS    | C9        | R10      | PB2        | CN10-15              |
| GND    | GND       |          |            | CN10-5, 17, 22, 27; CN9-12 (next to CLK) |

- DQS is only needed for `q1` on the Nucleo. The Au drives it during every
  read anyway; the Nucleo has a pull-down on PB2. Its pair partner on the Au
  (T10, A49) is unused, so it can't couple into anything.
- NCS (T8) and IO2 (T7) are still pair L21, so the NCS glitch filter from
  `../nucleo_ospi` is kept.

## Transaction format

Clock mode 0, no address phase. The instruction is 8 SDR cycles on IO0, MSB
first; the opcode gives the data width. The data phase is DTR. The opcodes
are made up (only 0x0D is a flash DTR read) and differ from the SDR ones, so
the SDR firmware gets no answer from this design instead of garbage:

| Transaction           | 1 line | 4 lines | 8 lines | Dummy cycles | Data                    |
| --------------------- | ------ | ------- | ------- | ------------ | ----------------------- |
| read (Au -> Nucleo)   | `0x0D` | `0x6D`  | `0x8D`  | 8            | the line, then 0xFF     |
| write (Nucleo -> Au)  | `0x0E` | `0x3E`  | `0x8E`  | 0            | up to 256 bytes kept, + padding |

- Per CLK cycle: 8 lines carry 2 bytes, 4 lines 1 byte (high nibble on the
  rising edge), 1 line 2 bits (write on IO0, read on IO1).
- The first data transfer is sampled on the rising edge after the
  instruction (writes) or after the dummy cycles (reads). This follows from
  RM0468 (the OCTOSPI changes its outputs on the falling edge in SDR and
  samples DTR data half a cycle after the device sends it) but is still to
  be confirmed on hardware.
- **Write padding:** the Au processes each data cycle at the falling edge
  after it, and CLK stops after the last data edge. So the Nucleo sends one
  more cycle than the data needs: 1 extra byte, 2 on 8 lines (to keep the
  length even, which octal DTR needs). The padding is never stored.
- `DUMMY` (8) in `alchitry_top.sv` must match the Nucleo's `d<n>`, as before.

## Design

Only `src/ospi_peripheral.sv` differs from `../nucleo_ospi` in substance;
`alchitry_top.sv` adds the DQS pin and the IDELAY reference clock.

- **I/O cells.** CLK drives a BUFIO for the I/O cells and a BUFR for the
  fabric logic (falling edge only), as before. The I/O registers become DDR:
  - inputs: IDELAYE2 (fixed) -> IDDR in `SAME_EDGE` mode. At each rising
    edge it gives that edge's sample and the falling edge's before it; the
    fabric keeps the rising sample for one more cycle, so it gets both
    transfers of a cycle together, one falling edge later.
  - outputs: ODDR in `SAME_EDGE` mode on the inverted BUFIO clock: at a
    falling edge it takes both transfers of a cycle and sends the first
    right away, the second at the next rising edge.
  - the tristate registers stay SDR (one cycle early on, off with NCS).
  - DQS: one more ODDR + tristate register, so it has the same path as the
    data: low in the cycle before the data (preamble), then high with the
    first transfer of each cycle and low with the second.
- **Buffers.** Two 128 x 8 distributed RAMs per direction (even and odd
  bytes), so an 8-line cycle reads or writes two bytes at once.
- **IDELAY.** CLK reaches the IDDRs through BUFIO about 2.3 ns later than the
  data, and with DHQC the Nucleo changes the data only a quarter period after
  each edge: without help the write hold check fails above ~90 MHz. A fixed
  IDELAYE2 of `IN_DELAY` = 5 taps (78 ps each, plus about 0.75 ns of its
  own) centres the window. The IDELAYs need an IDELAYCTRL with a 200 MHz
  reference clock: an MMCM in `alchitry_top.sv` (100 MHz x 10 / 5).
- NCS handling (async preset, glitch filter) is unchanged.

## Scripts

| Script            | What it does                                                    |
| ----------------- | --------------------------------------------------------------- |
| `./build.sh [-t] [-f]` | Vivado batch build to `vivado/`; `-t` timing, `-f` flash   |
| `./timing.sh`     | slack table for CLK = 50..140 MHz, read clock-to-out, delay window, DQS skew (`timing.tcl`) |
| `./flash.sh [-r]` | load the .bin with the Alchitry loader (`-r`: RAM only)         |
| `./sim.sh`        | xsim testbench `sim/tb_top.sv`                                  |
| `./serial_test.py -n 100 -i f50,l8,q0,y40` | round trip with READ and WRITE checks; `-i` sets up the Nucleo first |

`serial_test.py -i` takes the Nucleo_OSPI_DTR settings: `f<MHz>`, `l<n>`,
`q<n>` (DQS), `y<n>` and `k<n>` (delay block unit and tap), `d<n>`,
`w<n>` (warmup read length, see below); the positional form is `f,l` (`-i 50,8`). There is no `s<n>`: DTR needs the
sample shift off.

Each test line starts with its 6-digit number, so `--start <n>` (number
of the first line) selects the data: `--start 25200` gives the IO1 pattern
that sets the late edge at 110 MHz ("Data patterns matter" below).
`--random` replaces the printable ramp after the number by pseudo-random
bytes (all values but 0x0A), the same for the same `--seed` and line
number, so a failing line can be repeated with `--start`.
With `e1` in `-i` the Nucleo writes back the bytes it just read instead
of its fox text, so `--random` data goes through the write path too (the
WRITE check compares the Au's echo with the Nucleo's "TX:" line).

The testbench runs the serial_test.py sequence for 1, 4 and 8 lines, without
and with DQS:
- the controller model writes a quarter cycle after each edge (DHQC), with
  the padding cycle,
- reads without DQS are sampled half a cycle after the Au sends them, reads
  with DQS a quarter cycle after each DQS edge,
- a 196-byte read and 256-byte write round fills the echo FIFO, and a last
  round puts NCS glitches in a read and a write.

All 8 rounds pass (with the unisims IDDR/ODDR/IDELAY models).

## Timing (from `timing.sh`)

The routed design meets all constraints at 100 MHz. Writes (Nucleo -> Au,
with the DS13313 DHQC timing and +-0.5 ns wire skew) and the logic clocked
by CLK, worst slack in ns:

| CLK     | write setup | write hold | sck internal |
| ------- | ----------- | ---------- | ------------ |
| 50 MHz  | 3.02        | 3.03       | 6.00         |
| 75 MHz  | 1.35        | 1.36       | 2.66         |
| 100 MHz | 0.52        | 0.53       | 1.00         |
| 110 MHz | 0.29        | 0.30       | 0.54         |
| 125 MHz | 0.02        | 0.03       | -0.01        |
| 140 MHz | -0.20       | -0.18      | -0.43        |

Reads (Au -> Nucleo) can't be checked like that. Each transfer is on the
pins for only half a period, and the Au's clock-to-out time (CLK pin to data
pin) is 3.19 ns in the fast corner and 8.30 ns in the slow corner, the same
for all 8 lines and DQS (within 0.03 ns):

- **`q0`**: the Nucleo samples half a period after each launch, plus its
  delay block D. With its 3.0 + 1.5 ns setup + hold, no single D fits both
  corners above ~50 MHz (timing.sh prints the window per rate). On one board
  at one temperature the spread is much smaller, so D (`y`, `k`) is tuned on
  the hardware, as for SDR. The needed delay is about the round trip minus
  half a period: several ns at 100 MHz, which may need `k` > 1.
- **`q1`**: what counts is the skew between DQS and the data, at most +-1 ns
  at the Nucleo (DS13313). At the Au's pins it is 0.02 ns; the rest is the
  wires.

## Bring-up

Status 2026-12-06: works on the hardware, 8 lines. With random data,
70 MHz with DQS (`q1 k1 y96`) is clean (10000/10000); 100 MHz without DQS
and 110 MHz with DQS pass long runs with ramp data only ("Random data"
below). The steps are kept for reference.

0. Wiring: as `../nucleo_ospi`, plus DQS (Au C9 -> PB2, CN10-15). It can be
   wired from the start; with `q0` the Nucleo ignores it.
1. Build and flash the Au (`./build.sh -t -f`), flash Nucleo_OSPI_DTR
   (`pio run -t upload`; the SDR firmware doesn't know the DTR opcodes).
   Check with `?` that `d` is 8 (= `DUMMY` in `alchitry_top.sv`).
2. 10 MHz, `q0`, where timing doesn't matter, so errors are format errors:
   ```
   ./serial_test.py -n 20 -i f10,l1,q0,y0
   ./serial_test.py -n 20 -i f10,l4,q0,y0
   ./serial_test.py -n 20 -i f10,l8,q0,y0
   ```
   - read off by exactly one byte on 8 lines (a nibble on 4): the
     first-edge (rising) assumption is wrong.
   - WRITE fails but READ is fine: padding (1 byte, 2 on 8 lines) or
     even/odd byte order.
   - debug: `-v` for the first difference; the Nucleo's `t` (one
     transaction without DRQ) for the scope (CLK, IO0, DQS).
3. DQS at 10 MHz: `-i f10,l8,q1`. `q0` OK but `q1` failing points at DQS
   polarity or preamble.
4. Raise CLK (25 -> 50 -> 75 -> 100 MHz):
   - writes should have margin up to ~110 MHz (timing table above).
   - reads with `q0`: sweep `y` at each rate (start around `y40`, `-n 100`),
     raise `k` if `y128` at `k1` isn't enough.
   - then the same with `q1`: only the DQS-to-data skew counts (+-1 ns);
     this should help if `q0` is round-trip limited.
   - targets (DS13313): 110 MHz without DQS, 100 MHz with DQS.
5. Record the results in a table here, like the SDR one in
   `../nucleo_ospi/README.md`.

### Results so far (2026-12-05)

The firmware must be Nucleo_OSPI_DTR: with the SDR firmware the Au ignores
the opcodes (no echo after the first line, READ all 0xFF).

| CLK    | lines   | DQS  | delay           | result                                   |
| ------ | ------- | ---- | --------------- | ---------------------------------------- |
| 10 MHz | 1, 4, 8 | `q0` | `y0`            | 20/20 each: format confirmed             |
| 10 MHz | 4, 1    | `q1` | `y0`            | READ fails: edge-aligned DQS needs a delay |
| 10 MHz | 8       | `q1` | `y64 k1`        | 100/100: DQS polarity/preamble confirmed |
| 50 MHz | 8       | `q0` | `y0` / `y16` / `y32..y128` `k1` | 0/50, 35/50, 50/50       |
| 75 MHz | 8       | `q0` | `y0..y128` `k1` | all fail, READ only (see below)          |
| 75 MHz | 8       | `q0` | `k2` `y32` / `y48` / `y64` | 0/50 each (too early)         |
| 75 MHz | 8       | `q0` | `k2` `y80`      | 39/50 (early edge)                       |
| 75 MHz | 8       | `q0` | `k2` `y84..y104` | 100/100 each                            |
| 75 MHz | 8       | `q0` | `k2` `y108` / `y112` / `y128` | 98/100, 23/50, 0/50 (too late) |

At 75 MHz with `k1` (`y64`) writes and echo are fine; READ byte 0 is always
0xFF (the preamble cycle) and other bytes have bits from the neighbouring
byte: the Nucleo samples too early, so more delay is needed than `y128` at
tap 1. With `k2` the passing window is `y84..y104` (centre about `y94`).

Press the Au reset button before a sweep, and again after a sweep that
fails everywhere (a failed exchange can leave the Au stuck).

#### 100 MHz, 8 lines, `q0`, `d8`

| Au outputs          | delay                      | lines 1..99 OK (line 0 always fails) |
| ------------------- | -------------------------- | ------------------------------------ |
| SLEW FAST, DRIVE 16 | `k2` `y80..y112`           | ~0: byte 64 reads F7/FD              |
| SLEW FAST, DRIVE 8  | `k2` `y88..y104` / `y112`  | 23..25 / 80                          |
| SLEW SLOW, DRIVE 8  | `k2` `y100..y108` / `y112` | ~59 / 80 (byte 64 = F7)              |
| SLEW SLOW, DRIVE 8  | `k2` **`y116`**            | **99/100**                           |
| SLEW SLOW, DRIVE 8  | `k2` `y120` / `y124` / `y128` | 92 / 33 / 0 (too late)            |
| SLEW SLOW, DRIVE 8  | `k3` `y72` / `y76` / **`y80`** / `y84` / `y88` | 58 / 73 / **99** / 84 / 0 |

So octal DTR works at 100 MHz (200 MB/s) without DQS, but the window is
only one `y` step wide. Long runs at `k2 y116`: 999/1000 (64-byte lines),
998/1000 with `--length 196` (one late-side error, byte 9 0x21 -> 0x20). Findings on the way:

- **Byte 64 (F7/FD):** the 0x0a -> 0xff transition at the end of the line,
  6 lines rising together, read the two lines that stay high (IO3, IO1) as
  0: switching noise. It is the early edge of the window; lowering DRIVE
  and the slew rate (`constraint/alchitry.xdc`) made it much rarer. Six
  GND wires were already in place.
- **Line 0 after every new setup fails:** the first read after the Nucleo
  sets up the OCTOSPI has one CLK cycle different latency (at `d7` line 0
  looked right and all others were a cycle early). The 1 s `--settle`
  wait didn't help: it takes a transfer, not time. Nucleo_OSPI_DTR now does
  one throwaway 2-byte read before the first exchange after `f l d q k y`.
  With it: 110 MHz `q1 k1 y60`, `--length 196`, **1000/1000**.
- **Nucleo stuck:** after failed 100 MHz reads with the delay block on, all
  reads returned 0x00 at any rate and delay until the Nucleo's reset
  button. Nucleo_OSPI_DTR `set_clk` now aborts, switches the delay block
  off and RCC-resets OCTOSPI1 and the I/O manager before each setup, and
  sweeps no longer get stuck.

#### 100 MHz, 8 lines, `q1` (DQS), `d8`, SLEW SLOW + DRIVE 8

| delay `k1`         | lines OK (of 100, line 0 always fails) |
| ------------------ | -------------------------------------- |
| `y16`              | 3 (too early)                          |
| `y32`              | 81 (byte 64 = F7, as with `q0`)        |
| `y48`, `y64`       | **99** each                            |
| `y80`              | 98 (one late-side bit)                 |
| `y96..y128`        | 0 (too late)                           |

With DQS the window is several steps wide at `k1` (y48..y64, about 1 ns
with `k1 y128` ~ 5 ns), against a single step at `k2` for `q0`.

Fine sweep: `y36` 91, `y40` 96, `y44` 98, **`y48..y76` 99 each**. Long run
at the centre, `k1 y62`, `--length 196`: **999/1000** (only line 0).

110 MHz, `q1`, `k1`: `y44` 98, **`y52..y68` 99 each**, `y76` 45 (too
late). Writes still fine.

Long run at 110 MHz `k1 y60`, `--length 196`: **999/1000** (only line 0):
octal DTR with DQS at **220 MB/s**, above the 100 MHz DS13313 gives for
DQS at 3.3 V.

120 MHz, `q1`, `k1 y52..y68`: 29..0/100. Now WRITE fails too (byte 113
0x20 -> 0x30, IO4, every failing line), as the timing table predicts
(write setup/hold slack ~0 at 125 MHz); from `y64` READ fails as well.

Not pursued: tuning `IN_DELAY` (5 taps) in `ospi_peripheral.sv` for
120 MHz writes.

### Regression after simplifying `ospi_peripheral.sv` (2026-12-05)

The write-enable and read-output logic was rewritten without changing its
function (sim: 8 rounds, 0 errors; timing table above from this build).
On the hardware:

| CLK     | lines   | DQS  | delay    | length | result                       |
| ------- | ------- | ---- | -------- | ------ | ---------------------------- |
| 10 MHz  | 1, 4, 8 | `q0` | `y0`     | 64     | 20/20 each                   |
| 10 MHz  | 8       | `q1` | `k1 y64` | 64     | 99/100 (line 0, see below)   |
| 100 MHz | 8       | `q0` | `k2 y116`| 196    | **1000/1000**                |
| 100 MHz | 8       | `q0` | `k2 y116`| 64     | **1000/1000**                |
| 110 MHz | 8       | `q1` | `k1 y60` | 196    | **100/100**                  |

With the Nucleo reflashed (2-byte warmup read), line 0 passes at 100 and
110 MHz, but still failed at 10 MHz with DQS. Nucleo_OSPI_DTR's `w<n>`
sets the warmup length (even, 0..196, `w0` = off); with it:

| CLK     | DQS  | delay    | warmup | line 0 |
| ------- | ---- | -------- | ------ | ------ |
| 10 MHz  | `q1` | `k1 y64` | `w0`   | fails  |
| 10 MHz  | `q1` | `k1 y64` | `w2`   | fails  |
| 10 MHz  | `q1` | `k1 y64` | `w196` | OK (100/100) |
| 110 MHz | `q1` | `k1 y60` | `w0`   | fails  |
| 110 MHz | `q1` | `k1 y60` | `w2`   | OK     |

So the warmup is needed at every rate, and 2 bytes is too short at 10 MHz
with DQS. The default is now `w196` (one full read, once per setup). The
earlier 10 MHz `q1` 100/100 was probably with firmware from before the full
OCTOSPI reset in `set_clk`.

With `w196` as the default, line 0 included: 10 MHz `q1 k1 y64` **100/100**,
100 MHz `q0 k2 y116` 196 bytes **1000/1000**, 110 MHz `q1 k1 y60` 196 bytes
**1000/1000**.

Long runs, 196-byte lines:

| CLK     | DQS  | delay     | result                                        |
| ------- | ---- | --------- | --------------------------------------------- |
| 110 MHz | `q1` | `k1 y60`  | **10000/10000** (< 3e-4 per line, 95%)        |
| 110 MHz | `q1` | `k1 y52`  | **10000/10000** lines 0..9999, **10000/10000** lines 20000..29999 |
| 100 MHz | `q0` | `k2 y116` | 2 fails in ~1900 lines (lines 938, 1878), stopped |

Both `q0` failures are the same as the late-side error of the earlier
998/1000 run: READ byte 9 `0x21` -> `0x20`, IO0 only. Bytes 8 and 9 are
`0x7E`, `0x21` on those lines, one CLK cycle (rising, falling edge): IO0
rises while IO1..IO4 and IO6 fall. With the sampling point at the edge of a
one-step window, IO0 arriving a little late in that switching noise reads
the old 0. Not purely data-dependent (line 468 has the same bytes and
passed). So without DQS, 100 MHz fails about once per 1000 lines; with DQS,
110 MHz had none in 10000.

**Data patterns matter (110 MHz, `q1`, 2026-12-05):** a 50000-line run at
`k1 y60` was clean until line 25200, then failed most lines in 25200-25399
and many in 25600-25699: READ byte 2 `0x35` -> `0x37`, IO1 only. Each line
starts with its number, so bytes 1..3 there are `'2'`, `'5'`, `'2'`/`'3'`/
`'6'`: IO1 is high, low for one transfer (4.5 ns), high again, while IO0
and IO2 switch the opposite way. Lines with IO1 staying low in byte 3
(`'0'`, `'1'`, `'4'`, `'5'`) passed, and fewer lines switching made it rarer.
Lines below 20000 never have this pattern, so the earlier sweeps and the
10000-line run missed it. `serial_test.py --start` (number of the first
line) selects such data. On lines 25200..25399: `y44`, `y48`, `y52`, `y56`
200/200, `y60` and up fail: the sample point was late for this pattern.
The early edge stays where the byte 64 pattern puts it (`y44` 98/100 on
lines 0..99), so the window for all patterns seen is about **`y48..y56`**,
not `y48..y76`. At the centre, `k1 y52`: lines 0..9999 **10000/10000**,
lines 20000..29999 **10000/10000**.

Debug aid: `LED_OPCODE = 1` in `src/alchitry_top.sv` shows the last
received opcode on the LEDs instead of the status bits (0xA5 before the
first); it is 0 again.

### Random data (2026-12-06)

`serial_test.py --random` fills each line after its number with
pseudo-random bytes (all values but 0x0A; `--seed`). With DQS, `k1`,
200-1000 lines per setting:

| CLK     | `y` tried | result                                              |
| ------- | --------- | --------------------------------------------------- |
| 110 MHz | 32..52    | best 178/200 (`y40`); `y52` failed 30 of 51 lines   |
| 100 MHz | 40, 52, 64 | 178, 185, 81 of 200                                |
| 90 MHz  | 48, 64    | 195, 199 of 200                                     |
| 80 MHz  | 56..104   | `y64..y80` 200/200 on seed 1, but seed 2: `y72` and `y80` fail 1-2 per 1000 |
| 70 MHz  | 72..128   | `y88`, `y104` 1000/1000; `y72` 999, `y112` 997      |

Long run: **70 MHz `k1 y96`, seed 3: 10000/10000** (140 MB/s).

Failure types (`-v` shows the bytes around each one):

- **Late side** (too high `y`): even bytes, a 0 read as the next
  transfer's 1, mostly IO4/IO5. At 110 MHz `y52`, 26 of 30 were a single
  low transfer between two highs.
- **Early side** (too low `y`): IO3 (and IO2) still showing the previous
  value, mostly odd bytes.
- **Ground bounce**: a line that stays low reads 1 when 6-7 others fall at
  once (seed 2 line 823, `f7 02 f2`: IO3 is 0 in all three bytes, read 1
  in the middle one). Repeatable; gone with a later sample point (`y80` at
  80 MHz), which then runs into the late side.

At 80 MHz and up the early and late failures overlap: no `y` is clean.
DRIVE 4 instead of 8 on the Au fixed the ground-bounce lines but made short
low pulses read 1, several bytes per line: worse, so DRIVE 8 stayed.

So the clean ramp-data results above (100 MHz `q0`, 110 MHz `q1`) hold for
that data only. The rate that is clean for any data on this wiring is
**70 MHz with DQS**.

Writes with random data (Nucleo `e1`: it writes back the bytes it just
read, so the WRITE check compares the Au's echo with the Nucleo's "TX:"
line, independent of read errors), seed 4, `q1 k1`:

| CLK     | `y`  | lines | WRITE failures | READ failures |
| ------- | ---- | ----- | -------------- | ------------- |
| 10 MHz  | `y0` (`q0`) | 20 | 0           | 0             |
| 70 MHz  | 96   | 1000  | **0**          | **0**         |
| 100 MHz | 52   | 438   | **0**          | 29            |
| 110 MHz | 52   | 1000  | 3 (bytes 21, 21, 109: `10`->`30`, `28`->`38`, `08`->`18`) | ~590 lines |

So writes have more margin than reads (the H7 drives, with DHQC, and the
Au samples in the middle of each transfer), but at 110 MHz random data
finds failures there too. 70 MHz is clean in both directions.

## What this means in practice

Findings from one board at one temperature, on jumper wires, with an FPGA
as the OSPI device (results under "Bring-up" above). In short: octal DTR works, but with any
data only up to about 70 MHz with DQS (140 MB/s) on this wiring. 100-110 MHz
passes long runs with friendly data and fails with random data.

**1. Use DQS for reads.** Without DQS the H7 samples on its own clock, after
the round trip CLK out -> device clock-to-out (3-8 ns on the Au) -> wires
back, while a DTR transfer at 100 MHz lasts 5 ns. The delay block has to
make up most of that, and the window was one `y` step wide (`k2 y116`):
temperature, supply or another board would move it. With DQS only the skew
between strobe and data counts, so the window no longer depends on the
round trip. That is why octal flash and HyperRAM (RWDS) have a strobe.
Without one, DTR at these rates needs short PCB traces, a fast device and a
calibrated delay.

**2. Test with random data.** A test line that is mostly a printable ramp
passed 10000/10000 at 110 MHz and 1000/1000 at 100 MHz; random bytes
(`serial_test.py --random`) failed 1 line in 10 at the same settings, and
no `y` was clean at 80-110 MHz. Ramps and text rarely put a single short
pulse on one line, or switch most lines the same way at once. A test that
never sends the worst patterns measures the best case.

**3. Signal integrity sets the limit, not the logic.** Three effects, all
from 10 cm jumper wires with a few GND wires:
- ground bounce: when 6-7 outputs fall together, a line that stays low
  reads 1 (rising together: a line that stays high reads 0). Sampling later
  avoids it, until the next effect starts.
- short pulses: a single low transfer between two highs (6-7 ns at
  70-80 MHz) arrives too narrow and reads 1. Weaker drivers make it worse:
  DRIVE 4 on the Au cured the ground bounce but broke more pulses.
- skew between lines: IO3 settles last, IO4/IO5 change first, and DQS
  samples all lines at one moment.

At 80 MHz and up these windows don't overlap. On a real board: solid
ground plane, short equal-length traces, ground between the signals, series
termination; then the 100+ MHz the H7 is rated for becomes realistic.

**4. Do a dummy read after every OCTOSPI reconfiguration.** After a clock
or delay block change the first read had different latency (shifted by a
cycle), at 10 MHz with DQS and from 75 MHz up. A 2-byte throwaway read was
not always enough, a full-length one was (`w196`). Flash drivers often hide
this by reading the ID or SFDP first. Root cause unknown; it may come from
setting the delay block by hand, without its calibration.

**5. Writes are the easy direction.** With DHQC the H7 shifts its outputs by
a quarter cycle, so the data arrives centred on the clock edges. With
random data (Nucleo `e1`: write back what was read) writes were clean at
70 MHz (1000 lines) and 100 MHz (438 lines, while reads failed 1 line in
15), and failed 3 lines in 1000 at 110 MHz: a 0 read as 1 on IO4/IO5. With
the fox text they had passed up to 110 MHz; at 120 MHz the FPGA's input
timing was the limit, not the H7.

**6. 999/1000 is not a pass for a product.** One failing line in 1000 is a
1e-3 error rate. A product needs zero errors over billions of transfers,
over temperature and supply. So: run well inside the window, centre the
delay, calibrate at startup, and use CRC or read-back where data matters.

**7. FPGA as the OSPI device.** Check the differential pair partner of NCS
and CLK: here a data line glitched NCS through its pair partner (fixed with
a chip-select glitch filter). An FPGA's clock-to-out (3-8 ns) is much worse
than a memory chip's, so an FPGA peripheral needs DQS even more.

Bottom line: on jumper wires, octal DTR with DQS is reliable for any data
at 70 MHz (`k1 y96`, window `y88..y104`: 10000 random lines clean). The
higher rates need a proper board, not other settings.
