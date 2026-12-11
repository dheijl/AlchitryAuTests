# Octal SPI (OCTOSPI) between the Au and a NUCLEO-H723ZG

> **Superseded (2026-12-11):** SDR now lives in
> [`../nucleo_ospi_dtr`](../nucleo_ospi_dtr) with the
> [Nucleo_OSPI_DTR](https://github.com/dheijl/Nucleo_OSPI_DTR) firmware
> (Nucleo `s2`: SDR with the sample shift; the opcode selects SDR or DTR).
> That version has MDMA (a continuously running CLK), IDELAY deskew per
> line, PRBS and status opcodes and `autocal.py`, and is clean up to
> 140 MHz on 8 lines (its README, "SDR data" and "SDR on hardware"). The
> results below were measured with the HAL's byte-by-byte FIFO access,
> which stalls CLK between data cycles. This design and its README stay
> as history.

The octal follow-up to [`../nucleo_spi/sck_sv`](../nucleo_spi/sck_sv), which
runs single-bit SPI mode 1 up to 88 MHz. The NUCLEO-H723ZG's OCTOSPI1 is the
controller and runs the Nucleo_OSPI firmware (PlatformIO project next to
Nucleo_SPI). The plan this follows is in
[`../teensy_spi/OCTOSPI_H723_notes.md`](../teensy_spi/OCTOSPI_H723_notes.md).

What the design does is the same as sck_sv. The serial-port side
(1 Mbaud) hasn't changed, so `serial_test.py` works the same way:

1. Characters from the serial port are echoed and stored in a transmit
   buffer. A newline raises DRQ.
2. The Nucleo **reads** 196 bytes: the line, then 0xFF filler.
3. The Nucleo **writes** its "quick brown fox" text (196 bytes). The Au echoes
   those bytes to the serial port, and the next line can start.

## Wiring

All Au pins are in bank 14, the same bank as the clock-capable CLK pin, because
BUFIO only reaches its own bank. CLK, NCS and DRQ stay on the sck_sv pins
(C45, A2, A8), and IO0/IO1 take the old MOSI/MISO pins (A6, A9). In 1-line
mode IO0 is the Nucleo's output and IO1 its input, just like MOSI and MISO.
The Nucleo pins are from Nucleo_OSPI's README, with default solder bridges.

| Signal | Au Br pin | FPGA pin | Nucleo pin | Nucleo header        |
| ------ | --------- | -------- | ---------- | -------------------- |
| CLK    | C45       | N11      | PF10       | CN9-11               |
| NCS    | A2        | T8       | PG6        | CN10-13              |
| DRQ    | A8        | R8       | PE14       | CN10-8               |
| IO0    | A6        | R5       | PD11       | CN10-23              |
| IO1    | A9        | P8       | PD12       | CN10-21              |
| IO2    | A3        | T7       | PF7        | CN9-26 (was PE2, CN9-14) |
| IO3    | A5        | T5       | PD13       | CN10-19              |
| IO4    | C42       | N13      | PE7        | CN10-20              |
| IO5    | C43       | P13      | PE8        | CN10-18              |
| IO6    | C48       | P10      | PE9        | CN10-4               |
| IO7    | C49       | P11      | PE10       | CN10-24              |
| GND    | GND       |          |            | CN10-5, 17, 22, 27; CN9-12 (next to CLK) |

- DQS is reserved for later on C9 (R10, bank 14) to PB2 (CN10-15). It isn't
  in the design yet.
- C46 (N12) is the other half of the CLK pin pair. It's left free.
- The FPGA has a pull-up on NCS and a pull-down on CLK, so it stays idle when
  the Nucleo isn't connected or running.
- Use several ground wires. Above a few tens of MHz, use a short ribbon cable
  with grounds between the signals.

## Transaction format

SDR, clock mode 0 (CLK low while NCS is high), no address phase. The
instruction is always 8 cycles on IO0, MSB first, and the opcode says how many
lines the data uses. These are the usual SPI flash opcodes for 1-1-1, 1-1-4
and 1-1-8:

| Transaction           | 1 line | 4 lines | 8 lines | Dummy cycles | Data                    |
| --------------------- | ------ | ------- | ------- | ------------ | ----------------------- |
| read (Au -> Nucleo)   | `0x03` | `0x6B`  | `0x8B`  | 8            | the line, then 0xFF     |
| write (Nucleo -> Au)  | `0x02` | `0x32`  | `0x82`  | 0            | up to 256 bytes kept    |
| loop read             | `0x13` | `0x7B`  | `0x9B`  | 8            | what the last write stored |
| loop write            | `0x12` | `0x42`  | `0x92`  | 0            | as write, but no echo, no DRQ |

- 1-line data: write on IO0, read on IO1. 4-line: IO0-IO3, high nibble first.
  8-line: IO0-IO7.
- Because the opcode carries the width, the Au needs no bus-width setting.
  `l1`/`l4`/`l8` on the Nucleo is all it takes. Unknown opcodes are ignored,
  and the Au doesn't drive the bus for them.
- The dummy cycle count is fixed in the Au (`DUMMY` in `alchitry_top.sv`,
  2..15) and must match the Nucleo's `d<n>` (default 8).
- Bus turnaround: the Nucleo releases IO after the instruction, and the Au
  starts driving one cycle before the first data cycle. It stops as soon as
  NCS goes high.
- The write ends the exchange: when NCS rises after it, the Au echoes it, empties the
  transmit buffer and goes back to collecting serial input. Reads before it
  can be repeated. A write without DRQ (Nucleo `t` command) is echoed too.
- **Loopback** (opcode + 0x10, for `loop_test.py`): a loop write stores
  its data in the receive buffer like a write, but the Au doesn't echo it
  to the serial port or raise DRQ. A loop read returns the receive buffer
  from address 0 (no 0xFF filler). Any write (loop or not) overwrites what
  a loop read returns.

## Design

`src/ospi_peripheral.sv` holds the OCTOSPI side, and `src/alchitry_top.sv` the
serial port, buffers and DRQ state machine. `fifo`, `simple_dual_port_ram`,
the UART modules and `reset_conditioner` are copied unchanged from sck_sv.

- **Clocking.** CLK (C45) drives a **BUFIO** for the registers in the I/O
  cells and a **BUFR** for the fabric logic.
  - Input registers (IOB) sample IO on the rising edge. The Nucleo changes IO
    on the falling edge.
  - The output and tristate registers (IOB) change on the falling edge, as a
    flash does.
  - The fabric logic runs on the falling edge only, half a cycle after each
    sample. CLK falls once more after the last rising edge, so the last
    written byte gets processed before NCS rises.
- **No FIFO crossing in the data path.** A transfer is at most a few hundred
  bytes, so the two buffers are 256 x 8 distributed RAMs with one side
  writing and the other reading:
  - transmit: written by the 100 MHz side before DRQ, read on CLK,
  - receive: written on CLK, read by the 100 MHz side after NCS rises.

  Neither side touches a buffer while the other one uses it. Only NCS is
  synchronised (and filtered, see below). Its rising edge tells the system
  side a transaction ended,
  and the SCK-domain status (last_rd, last_wr, rx_count) is stable from then
  on, because NCS doesn't reset it.
- **NCS** asynchronously sets `fresh` (so the first falling edge starts a
  new instruction) and presets the I/O cells' output and tristate registers.
  Those two registers share one set/reset input, so both need the same preset.
- **NCS glitch filter.** NCS going low acts at once, but NCS going high only
  counts after the 100 MHz clock has seen it high in two samples in a row
  (`ncs_hi`, so 20-40 ns late). Shorter glitches are ignored. The filter is
  needed because NCS (T8, A2) and IO2 (T7, A3) are the two halves of the
  pair IO_L21 and run side by side on the Au. See "Hardware test results".
- The `keep` attributes on the I/O registers stop synthesis from merging
  tristate registers that always have the same value (IO4-IO7). A merged
  register ends up in the fabric, which BUFIO can't reach.

## Scripts

Same as sck_sv:

| Script            | What it does                                                    |
| ----------------- | --------------------------------------------------------------- |
| `./build.sh [-t] [-f]` | Vivado batch build to `vivado/`; `-t` timing, `-f` flash   |
| `./timing.sh`     | slack table for CLK = 50, 75, 100, 125, 140 MHz (`timing.tcl`)   |
| `./flash.sh [-r]` | load the .bin with the Alchitry loader (`-r`: RAM only)         |
| `./sim.sh`        | xsim testbench `sim/tb_top.sv`                                  |
| `./serial_test.py -n 100 -i s1,f50,l8` | round trip with READ and WRITE checks; `-i` sets up the Nucleo first |
| `./loop_test.py -n 100000 -i s1,f100,l8` | loopback test run by the Nucleo at bus speed; only errors come back |

The testbench drives the whole top level with a serial port model and an
OCTOSPI controller model (1 ns wires each way). For 1, 4 and 8 lines, with
and without sample shift, it runs the serial_test.py sequence: line, DRQ,
read, write, echo. Then a loopback round per width (loop write, two loop
reads, nothing on the serial port, no DRQ; 256 bytes for 8 lines). A round
that reads 196 bytes and writes 256 fills the echo FIFO. The last round puts 3 ns high glitches on NCS in the middle of a
read and a write. Everything passes. The testbench fails as expected when the
dummy count doesn't match, and when the NCS filter is taken out.

`serial_test.py` reports more than the first wrong byte: how many bytes are
wrong, and whether the rest is all 0xFF or shifted by a byte. `-v` also
prints the bytes around each failure.

### `loop_test.py`: loopback at bus speed

`serial_test.py` is limited by the serial ports: about 0.1 s per line,
mostly the Nucleo printing its "TX:"/"RX:" hex at 115200 baud. In
`loop_test.py` the Nucleo does the test itself (`r<n>` in Nucleo_OSPI):
per transfer it writes pseudo-random data with a loop write, reads it back
with a loop read and compares. Only error lines, a progress line per
second and a summary come back, so a run goes at bus speed. It tests the
OCTOSPI link only; `serial_test.py` still covers the whole path from the
PC through the Au's serial port.

- `-i` takes the same settings as `serial_test.py`; `--length` (1..256,
  default 256) is the bytes per transfer, `--seed` selects the data
  (transfer i gets the same data for the same seed and length).
- On a mismatch the Nucleo reads a second time. `READ`: the second read
  was right. `WRITE`: both reads returned the same wrong data: the Au stored
  it wrong, or a read error that repeats exactly because the second read
  sends the same bytes. On hardware the latter was common (SDR 100 MHz
  `y20`/`y40`: "WRITE" errors that a larger `y` removed), so treat the
  class as a hint. `READ2`: both reads wrong, differently. `XFER`:
  the OCTOSPI transfer failed (HAL error).
- Each error line has the number of wrong bytes, the first one, and the
  bits that were wrong (ORed over all bytes), which the script turns into
  IO lines for 4 and 8 lines. `--dump` adds the bytes read, written and
  read again, in hex.
- `--max-errors` (default 100) stops a run that fails everywhere; Ctrl-C
  stops it and still prints the summary.

## Timing (slow corner, from `timing.sh`)

| CLK     | write setup | write hold | read setup (s1) | read hold | sck internal |
| ------- | ----------- | ---------- | --------------- | --------- | ------------ |
| 50 MHz  | 8.51        | 7.43       | 9.67            | 0.52      | 6.13         |
| 75 MHz  | 5.17        | 4.10       | 3.00            | 0.52      | 2.80         |
| 100 MHz | 3.51        | 2.43       | -0.33           | 0.52      | 1.13         |
| 125 MHz | 2.51        | 1.43       | -2.33           | 0.52      | 0.13         |
| 140 MHz | 2.08        | 1.01       | -3.19           | 0.52      | -0.30        |

- **Read data is the limit.** CLK pin -> IBUF -> BUFIO -> output register ->
  OBUF takes 7.3 ns. With the Nucleo's 3 ns setup time that's 10.3 ns:
  - about **97 MHz with sample shift (`s1`)**, where the Nucleo samples a full
    cycle after the Au changes the data,
  - about **48 MHz without it (`s0`)**, where it samples half a cycle later.

  The wire delays come on top. sck_sv's measured limit was about 10% above
  its slow-corner estimate. On hardware the Nucleo's delay block got it to
  110 MHz (see below); DQS would remove the round trip altogether (see "Why
  no DQS yet").
- The tristate enable is slower than the data (3.1 ns vs 2.8 ns through the
  output buffer). It turns on a cycle early and has a 2-cycle multicycle
  constraint.
- Write data (Nucleo -> Au) has margin to spare. The internal 140 MHz
  failure is the half-cycle path from the IO input registers to the opcode
  decoder, which only matters above the read limit.

## Hardware test results

Au with the Nucleo running Nucleo_OSPI, jumper wires,
`serial_test.py -i <s,f,l> --length 196` (READ and WRITE checked, test data
in every byte).

### Before the NCS filter (2026-12-04)

10 MHz passed at all widths, and 25 and 50 MHz passed on 8 lines. At 75 and
90 MHz, reads on 4 and 8 lines failed in the same way: the Au stopped driving
the bus in the middle of the read, and the Nucleo then read whatever the
floating lines held (the last byte repeated, or 0xFF).

- 8 lines: always from byte 8 on, in lines whose byte 7 is 0x2f, 0x3d, 0x3e,
  0x3f, 0x4f or 0x5f after a space (0x20) at byte 6. That's 4 to 6 lines
  rising together, including IO2.
- 4 lines: at the nibble change 2 -> f (in 0x2f), where IO2 rises together
  with two other lines.
- 1 line (IO2 not driven): no errors at 90 MHz.

The Au's own read data, with IO2 among the rising lines, put a glitch on NCS
(IO2 and NCS are a pin pair on the Au board). NCS high switched the drivers
off. The NCS filter fixed it; moving NCS to a pin whose pair partner is unused
would have too (for example A28 = N6, with A27 left free).

### With the NCS filter

| CLK    | Lines | Sample shift | Test     | Result      |
| ------ | ----- | ------------ | -------- | ----------- |
| 75 MHz | 8     | s1           | `-n 256` | 256/256 OK  |
| 90 MHz | 8     | s1           | `-n 256` | 256/256 OK  |
| 90 MHz | 4     | s1           | `-n 256` | 256/256 OK  |
| 95 MHz | 8     | s1           | `-n 256` | OK          |
| 100 MHz | 8    | s1           | `-n 256` | fails: IO2 only, reads the previous bit (8-16 bytes per line) |

### IO2 was the slow line

At 100 MHz every READ error was bit 2 (IO2) holding the previous value
(0x30 read as 0x34, 0x25 as 0x21, 0x38 as 0x3c), in both directions. The
other seven lines and all writes were fine, and all jumpers are 10 cm.
IO2 was the odd one out on both boards:

- Nucleo: PE2 also runs to a second Zio pin (CN10-25). With IO2 moved to
  PF7 (CN9-26) there were fewer errors (1-8 bytes per failing line, some
  lines OK), but still only on IO2.
- Au: T7 (A3) is paired with NCS (T8). IO2 moved to A27 (M6), whose
  partner A28 is unused. That made it worse: every line failed from byte 0,
  14-26 bytes per line, still only IO2.

IO2 was the slow line on two Au pins and two Nucleo pins, so the pins were not
the cause. What moved along each time was the jumper wire itself (or the
Nucleo's internal IO2 path). IO2 went back to A3 (T7) with a new wire.

With the new wire (IO2 on A3 / PF7): 95 MHz OK, 97 MHz fails, still IO2
only (0x30 read as 0x34, 0x24 as 0x20, 0x28 as 0x2c). So it isn't the wire
either. The remaining suspect is the Nucleo's internal IO2 input path. The
next try was the Nucleo's delay block (Nucleo_OSPI `y<n>`, also accepted by
`serial_test.py -i`), which samples all lines a little later. That worked,
see below.


### With the Nucleo's delay block (`y<n>`)

The Nucleo_OSPI command `y<n>` delays the Nucleo's sampling by the OCTOSPI
delay block: tap 1, unit delay n-1, uncalibrated (`y128` is about 5 ns). The
earlier sampling point was fine for the other seven lines, but too early for
IO2. 8 lines, `s1`, `--length 196`, `-n 64` unless noted:

| CLK     | y10  | y30   | y60   | y90   | y120  | long run                  |
| ------- | ---- | ----- | ----- | ----- | ----- | ------------------------- |
| 100 MHz | OK   | OK    | OK    | OK    | OK    | (y0: 0/64, y1: 63/64, y5 to y128 OK) |
| 105 MHz | 25   | 63    | OK    | OK    | OK    |                           |
| 110 MHz | 0    | 0     | OK    | OK    | OK    | y90: 1000/1000 OK         |
| 115 MHz | 0    | 0     | 30    | OK    | OK    | y110: 999/1000            |
| 120 MHz | 0    | 0     | 0     | 32    | 51    | y128: still IO2 errors    |

(OK = 64/64, numbers = lines OK out of 64.)

- 110 MHz looked like the reliable rate here (110 MB/s on 8 lines,
  against 88 MHz / 11 MB/s for single-bit SPI in `../nucleo_spi`), but
  these runs used ramp data only. With random data **90-100 MHz is the
  clean range** and 110 MHz is not quite clean; see "Loopback runs with
  random data" below.
- As CLK goes up, the lowest delay that works goes up too. The upper end of
  the window wasn't reached: the Au needs several ns to change its outputs,
  so later sampling has plenty of hold margin.
- At 120 MHz (`y128`) the errors are single bytes, still on IO2 only, but a
  different pattern: IO2 reads 0 one cycle after it rose (0x35 read as 0x31
  after 0x33, 0x34). That looks like ringing or a reflection on the IO2 line
  (10 cm jumper wires, fast edges), which the late sampling point now hits.
  Possible next steps: lower DRIVE or slower SLEW on the Au outputs, a 22-33
  ohm series resistor, or a ribbon cable.

### Loopback runs with random data (2026-12-06)

`loop_test.py`: 256 pseudo-random bytes per transfer, written and read
back by the Nucleo (seed 1), 8 lines, `s1 y60` unless noted. Wiring as in
the DTR tests by then: the Br directly on the Au (the unused Ft board
removed) and an extra GND wire twisted with IO3.

| CLK     | half period | bad transfers           | per transfer | mostly           |
| ------- | ----------- | ----------------------- | ------------ | ---------------- |
| 40 MHz  | 12.5 ns     | 0 / 100,000             | < 1e-5       | -                |
| 50 MHz  | 10 ns       | 0 / 100,000             | < 1e-5       | -                |
| 60 MHz  | 8.3 ns      | 21 / 25 (stopped)       | ~0.8         | IO2 (1 read as 0) |
| 70 MHz  | 7.1 ns      | 101 / 1,203 (stopped)   | 8e-2         | IO0, IO7         |
| 75 MHz  | 6.7 ns      | 101 / 1,993 (stopped)   | 5e-2         | IO0, IO7, IO4, IO5 |
| 80 MHz  | 6.25 ns     | 29 / 100,000            | 3e-4         | IO5, IO7         |
| 85 MHz  | 5.9 ns      | 3 / 100,000             | 3e-5         | IO7              |
| **90 MHz**  | 5.6 ns  | **0 / 1,000,000**       | < 1e-6       | -                |
| **100 MHz** | 5.0 ns  | **0 / 1,000,000**       | < 1e-6       | -                |
| 110 MHz (`y90`) | 4.5 ns | 4 / 100,000          | 4e-5         | IO1 (0 read as 1) |

- **Use 90-100 MHz** (`s1,f100,l8,y80`: 100 MB/s): no error in 1,000,000
  random transfers each way. 110 MHz is close (4e-5). 40-50 MHz is clean
  too.
- **Delay window at 100 MHz:**

  | `y`        | y20             | y40              | y60                  | y80     | y100    |
  | ---------- | --------------- | ---------------- | -------------------- | ------- | ------- |
  | bad        | 10 in 9,038     | 10 in 52,086     | 0 in 2 x 1,000,000   | 0 in 100,000 | 0 in 100,000 |

  `y60` (seeds 1 and 7) is at the low edge; `y80` is the middle of what was
  tested (the upper edge wasn't looked for). The errors at `y20`/`y40` are
  on IO1 (`08` read as `0A`), the same transfers at both, and most were
  classed **WRITE**. But `y` only moves the Nucleo's read sampling: these
  were read errors that repeat exactly, because the second read sends the
  same bytes. So the firmware's READ/WRITE class is a hint at best.
- **Not monotonic: 60-85 MHz is worse than 90-100 MHz.** Most of these
  errors were classed WRITE, but see above: that may be wrong. In SDR both
  sides sample half a period after the other side switched; the error rate climbs as that half period
  grows from 5.6 ns (90 MHz) to 8.3 ns (60 MHz), and is gone at 10 ns
  (50 MHz). So the lines are disturbed for some 6 to 9 ns after a switching
  edge, probably ringing of the ground return on the jumper wires: at
  90-100 MHz the sample comes before it, at 50 MHz and below after it.
- **The pattern is simultaneous switching.** Every error (`--dump` at
  75 MHz) is at a byte where 6-8 lines switch the same way, and the one
  line that does something else is read as following them:

  | before -> bad byte | what happened                          |
  | ------------------ | -------------------------------------- |
  | `5F` -> `A0`       | all 8 lines flip; IO5 (0 -> 1) reads 0 |
  | `40` -> `FE`       | 6 lines rise; IO0 (stays 0) reads 1    |
  | `00` -> `FE`       | 7 lines rise; IO0 (stays 0) reads 1    |
  | `7F` -> `90`       | 6 lines fall, IO7 rises alone, reads 0 (3 times) |
  | `7F` -> `A0`       | 6 lines fall, IO7 rises alone, reads 0 |

  IO0 and IO7, the outer lines, are hit most. At 60 MHz it is almost only
  IO2, the line that was already slow at 97 MHz and up.
- Ramp data, as used for the earlier results above, almost never switches
  6-8 lines at once, which is why those passed at 75-95 MHz `y0`.
- The same holds for DTR (`../nucleo_ospi_dtr`, "Loopback runs"): random
  data finds what ramp data hides. There, 80 MHz is the realistic limit
  (160 MB/s, more than SDR's 100 MB/s).

## Bring-up

1. Wire it up, `./build.sh -f`, then flash Nucleo_OSPI.
2. 10 MHz, 1 line: `./serial_test.py -n 20 -i s0,f10,l1`.
3. 4 lines, then 8, still at 10 MHz: `-i s0,f10,l4`, `-i s0,f10,l8`.
4. Sample shift on, then raise CLK: `-i s1,f25,l8`, `f50`, `f75`, `f90`...
   and find the limit for each bus width.
5. Later: DTR, then maybe DQS (C9 -> PB2), see "Why no DQS yet".

`-i` sends Nucleo_OSPI serial commands before the test: `s<n>`, `f<MHz>`,
`l<n>` (and `d<n>`) in any order, or positionally as `s,f,l` (`-i 1,50,8`).
It implies `--nucleo auto`. The script prints the settings the Nucleo
reports, stops if it rejects one, and waits `--settle` seconds (default 1)
before the first line. The settings last until the Nucleo resets. Close any
serial monitor first: the script needs the ST-LINK port to itself.

### Why no DQS yet

Checked against RM0468 (OCTOSPI and DLYB chapters) and DS13313 (OCTOSPI
timing tables), 2026-12-04.

- **What DQS does.** DQS is an input on the H723, used for reads only. The
  device (here the Au) toggles it along with the read data, and the OCTOSPI
  samples on it instead of its own clock, so the CLK -> Au -> data round trip
  stops mattering. It's turned on with `DQSE` in the command (OCTOSPI_CCR) and
  passes through the same delay block as `y<n>` (unless `DLYBYP` is set):
  RM0468 suggests about half a period of delay in SDR and about a quarter in
  DTR. RM0468 doesn't limit DQS to DTR, but its only example is a DTR read and
  it doesn't say which DQS edge is used in SDR; only a hardware test can tell.
  At least 6 dummy cycles are recommended with DQS (we use 8).
- **DS13313 limits at 2.7-3.6 V, 20 pF:**

  | Mode                         | Max CLK |
  | ---------------------------- | ------- |
  | SDR                          | 140 MHz |
  | DTR without DQS (DHQC on)    | 110 MHz |
  | DTR with DQS (DHQC on)       | 100 MHz |

  The DQS figure assumes at most +-1 ns skew between DQS and the data lines.
  (The 87 MHz often quoted for DTR without DQS is the 1.71-3.6 V row.) So at
  3.3 V, DTR doesn't need DQS: it's rated higher without it.
- **DQS wouldn't fix the current limit.** SDR stops at 110-115 MHz because
  IO2 is late compared with the other seven lines (see the results above).
  That's skew between data lines, which a shared strobe has too; the round
  trip that DQS removes is already handled by `s1` and the delay block.
- **The real gain is DTR**, two transfers per clock: up to 220 MB/s on 8
  lines at 110 MHz. It changes both sides:
  - Au: DDR registers in the I/O cells (IDDR/ODDR), the transfer logic and
    buffers redone for 2 bytes per cycle, half the timing window (about
    4.5 ns at 110 MHz).
  - Nucleo: `DDTR` in the commands, `SSHIFT` off (required with DTR; the
    OCTOSPI samples half a cycle later by itself), `DHQC` on (needs a
    prescaler register value of at least 1; Nucleo_OSPI uses 1, i.e. divide
    by 2), even data lengths on 8 lines without DQS, new opcodes, and the
    delay block swept again.
- **Plan.**
  1. DTR without DQS, starting at a low CLK and sweeping `y`, as for SDR.
  2. If DTR stalls on the round trip rather than on line-to-line skew, add
     DQS: the Au drives it from an I/O-cell register next to the data
     (low during the dummy cycles, then toggling with the data), and the
     Nucleo gets PB2 as DQS and `DQSE` set.
  3. Optionally DQS in SDR, just to see whether the H723 uses it there.

  The pins are reserved (C9 / R10 -> PB2; R10's pair partner T10 / A49 is
  unused), so nothing needs rewiring.
- **The wiring may limit first.** At 120 MHz IO2 already looks like it
  rings on the 10 cm jumpers. Octal DTR will probably need a short ribbon
  cable with grounds and series resistors.
