# Octal SPI DTR between the Au and a NUCLEO-H723ZG

The DTR (double transfer rate) follow-up to [`../nucleo_ospi`](../nucleo_ospi),
which runs octal SDR reliably at 100 MHz (100 MB/s; 110 MHz only with
friendly data). Here the data moves on
both CLK edges, so 8 lines carry 2 bytes per cycle. DQS (a read strobe from
the Au) is optional. The NUCLEO-H723ZG runs the Nucleo_OSPI_DTR firmware
(PlatformIO project next to Nucleo_OSPI).

The serial side and the test sequence are the same as in `../nucleo_ospi`:
a line typed (or sent by `serial_test.py`) raises DRQ, the Nucleo reads it
back (196 bytes: the line, then 0xFF filler) and writes its "quick brown fox"
text, which the Au echoes to the serial port.

DRQ is a leftover of that original serial demo (it goes back to the
`teensy_spi` and `nucleo_spi` projects). The actual DTR work (loop tests,
PRBS, the calibrations, burn-in) doesn't use it: those transfers are
started by the Nucleo and never raise DRQ. It is kept for `serial_test.py`
(step 4 of `test_everything.sh`), the DRQ checks in `sim/tb_top.sv` and the
Nucleo's default wait loop (DRQ or a `t` command).

![NUCLEO-H723ZG wired to the Alchitry Au](docs/nucleo_ospi_dtr.jpg)

The test setup: the NUCLEO-H723ZG (left) wired to the Alchitry Au with a
Br breakout board on top (right), jumper wires for the signals and several
GND wires. Until 2026-12-06 an unused Ft board sat between the Au and the
Br; since then the Br is directly on the Au (the 75 MHz results below),
and one more GND wire (a free GND pin on the Br to a GND pin on the Nucleo's
Morpho header) is twisted with the IO3 wire (the 80-90 MHz results). Since
2026-12-08 the IO1 and IO4 wires are each twisted with a GND wire too
(see "Second run: IO1 and IO4 twisted with GND"), and since 2026-12-10
IO0 and IO7 as well ("Fourth run"). "What this means in practice" at the end covers what wiring
like this does at 100+ MHz.

Why DTR without DQS first, and DQS as an option: see "Why no DQS yet" in
`../nucleo_ospi/README.md`.

## Where it ended up (2026-12-11)

The rest of this README is in the order things were tried, with results
that later turned out wrong corrected where they stand. The outcome:

- **80 MHz with DQS is the rate to use:** 160 MB/s on the bus, margin in
  both directions (`y` ±2 and `j` ±2 clean), 20,000,000 random loop
  transfers and 5,000,000 PRBS writes without an error, at any transfer
  length up to 4 KB (`autocal.py` gives the same settings at 256 and at
  4096 bytes: "Calibration with 4 KB transfers"). The settings for 75, 80
  and 90 MHz: "Recommended settings per CLK rate". With IO0 and IO7
  twisted with GND too (2026-12-10) the 80 MHz margins grew further: 54
  clean `y` values, narrowest write window 21 taps (56 and 21 after the
  IO5 twist, 2026-12-11).
- **90 MHz (180 MB/s) has margin too since IO0 and IO7 were twisted with
  GND** (2026-12-10, "Fourth run: IO0 and IO7 twisted with GND"): 19 clean
  `y` values, IO0's write window 18 taps (it was 3), the same verification
  and all margins clean. Before that twist it passed without margin.
  A GND twist on IO5 afterwards widened IO4 (20 -> 37 taps) and IO5
  (12 -> 17); "Fifth run: IO5 twisted with GND". 75 and 80 MHz,
  recalibrated on that wiring (2026-12-11), show the same: IO4 +18-20
  taps, IO5 +4-5, reads unchanged; IO1 is now the narrowest write line at
  every rate. All three rates have a full-count `autocal.py` run on this
  wiring with every margin clean (90 MHz: 21 clean `y` values, IO1 12
  taps).
- **The clock runs continuously only with MDMA** (`u3,b2,x32,a2`: 32-byte
  read requests, the CPU writes the head of each write and stays off the
  bus during the data phase). The HAL's byte-by-byte FIFO access and the
  32-bit CPU access (`u1`) both stall CLK between data cycles, which made
  the early results look better than they were ("Correction: `u1` stalls
  CLK too").
- **Calibration is automatic:** `autocal.py` sets the read sampling (`y`,
  the Nucleo's DQS delay) and the write sampling per line (the Au's input
  delays `i`, `j`), harvests rare failing transfers and replays them,
  verifies with long random runs and checks the margins ("Everything in
  one run: `autocal.py`", "Calibrating from scratch"; "Checking a change
  without recalibrating" after a change; "Quick recalibration with
  `autocal.py`" for the shortest run).
- **The limits are the wiring and the STM32H72x:**
  - crosstalk and ground bounce on the jumper wires (twisting GND with
    IO3, CLK, IO1, IO4, IO0, IO7 and IO5 helped each time), and one DQS delay for all
    lines: the Nucleo can't deskew reads per line, the Au's Artix-7 HR
    banks have no output delay;
  - DQS only works on 8 lines (errata ES0491 2.8.8, `l1 q1` reads come
    back corrupted by the OCTOSPI: "4 KB loop buffer on hardware").
- **Without DQS** (`q0`) the read window at 100 MHz was one `y` step wide:
  usable for experiments only ("What this means in practice").
- **The Au's LEDs** show the bus phases (command, address, read, write):
  "LEDs" under "Design".
- **SDR data too** (2026-12-11): the same design and firmware also do
  SDR (`s2`: with the Nucleo's sample shift, `k2`), clean up to 140 MHz,
  the OCTOSPI's SDR rating (140 MB/s on the bus, below DTR at 90 MHz):
  full counts and all margins clean at 140 MHz, 41 clean `y` values,
  narrowest write window IO1 24 taps.
  Without the sample shift (`s1`) nothing works at 80 MHz. "SDR data" and
  "SDR on hardware" under "Transaction format".

4 KB transfers at the 256-byte settings: 1,000,000 loop transfers clean
at each of 75/80/90 MHz on the current wiring (2026-12-11, "4 KB loop
check on the current wiring").

Not pursued: memory-mapped mode. It suits devices that act as memory,
not a link test: the bus speed is the same, MDMA in indirect mode already
keeps CLK running, accesses would come as short bursts each with its own
command, and the Au would need a real address phase plus the OCTOSPI's
read-ahead and NCS timeout. Only worth it if the Au should act as memory
for an application (a new project).
100 MHz has no clean `y` even with every GND twist.

## Wiring

The same as `../nucleo_ospi` (all Au pins in bank 14, IO2 on the Nucleo's
PF7), plus DQS:

| Signal | Au Br pin | FPGA pin | Nucleo pin | Nucleo header                            |
| ------ | --------- | -------- | ---------- | ---------------------------------------- |
| CLK    | C45       | N11      | PF10       | CN9-11                                   |
| NCS    | A2        | T8       | PG6        | CN10-13                                  |
| DRQ    | A8        | R8       | PE14       | CN10-8                                   |
| IO0    | A6        | R5       | PD11       | CN10-23                                  |
| IO1    | A9        | P8       | PD12       | CN10-21                                  |
| IO2    | A3        | T7       | PF7        | CN9-26                                   |
| IO3    | A5        | T5       | PD13       | CN10-19                                  |
| IO4    | C42       | N13      | PE7        | CN10-20                                  |
| IO5    | C43       | P13      | PE8        | CN10-18                                  |
| IO6    | C48       | P10      | PE9        | CN10-4                                   |
| IO7    | C49       | P11      | PE10       | CN10-24                                  |
| DQS    | C9        | R10      | PB2        | CN10-15                                  |
| GND    | GND       |          |            | CN10-5, 17, 22, 27; CN9-12 (next to CLK) |

- DQS is only needed for `q1` on the Nucleo. The Au drives it during every
  read anyway; the Nucleo has a pull-down on PB2. Its pair partner on the Au
  (T10, A49) is unused, so it can't couple into anything.
- NCS (T8) and IO2 (T7) are still pair L21, so the NCS glitch filter from
  `../nucleo_ospi` is kept.

## Transaction format

Clock mode 0. The instruction is 8 SDR cycles on IO0, MSB first; the opcode
gives the data width. Only the PRBS and input delay opcodes have an
address phase (32 SDR cycles on IO0, MSB first). The data phase is DTR. The opcodes
are made up (only 0x0D is a flash DTR read) and differ from the SDR ones, so
the SDR firmware gets no answer from this design instead of garbage:

| Transaction          | 1 line | 4 lines | 8 lines | Dummy cycles | Data                            |
| -------------------- | ------ | ------- | ------- | ------------ | ------------------------------- |
| read (Au -> Nucleo)  | `0x0D` | `0x6D`  | `0x8D`  | 8            | the line, then 0xFF             |
| write (Nucleo -> Au) | `0x0E` | `0x3E`  | `0x8E`  | 0            | up to 256 bytes kept, + padding |
| loop read            | `0x1D` | `0x7D`  | `0x9D`  | 8            | what the last write stored (4 KB) |
| loop write           | `0x1E` | `0x4E`  | `0x9E`  | 0            | as write, but no echo, no DRQ   |
| PRBS write (+ seed)  | `0xA1` | `0xA4`  | `0xA8`  | 0            | checked by the Au, also stored  |
| PRBS read (+ seed)   | `0xB1` | `0xB4`  | `0xB8`  | 8            | PRBS from the seed, any length  |
| status read          | `0xC1` | `0xC4`  | `0xC8`  | 8            | 29 status bytes, then 0xFF      |
| set input delay      | `0xD0` | `0xD0`  | `0xD0`  | -            | none (address: tap, lines/CLK)  |

- Per CLK cycle: 8 lines carry 2 bytes, 4 lines 1 byte (high nibble on the
  rising edge), 1 line 2 bits (write on IO0, read on IO1).
- The first data transfer is sampled on the rising edge after the
  instruction (writes) or after the dummy cycles (reads). This follows from
  RM0468 (the OCTOSPI changes its outputs on the falling edge in SDR and
  samples DTR data half a cycle after the device sends it), and was
  confirmed on hardware at 10 MHz on 1, 4 and 8 lines ("Results so far").
- **Write padding:** the Au processes each data cycle at the falling edge
  after it, and CLK stops after the last data edge. So the Nucleo sends one
  more cycle than the data needs: 1 extra byte, 2 on 8 lines (to keep the
  length even, which octal DTR needs). The padding is never stored.
- `DUMMY` (8) in `alchitry_top.sv` must match the Nucleo's `d<n>`, as before.
- **Loopback** (opcode + 0x10, for `loop_test.py`): a loop write stores
  its data in the receive buffer like a write, but the Au doesn't echo it
  to the serial port or raise DRQ. A loop read returns the receive buffer
  from address 0 (no 0xFF filler). Any write (loop, PRBS or normal)
  overwrites what a loop read returns.
- **PRBS** (one direction at a time, e.g. for calibrating `y`): the seed
  comes in the address phase (1-1-xD), so every transfer stands on its own.
  Data: a 32-bit Galois LFSR, taps 32,22,2,1 (mask `0x80200003`), seed 0
  means `0xFFFFFFFF`; each byte is the low byte of the state, then the state
  advances 8 steps:

  ```c
  uint8_t prbs_byte(uint32_t *s) {
      uint8_t b = *s;
      for (int i = 0; i < 8; i++)
          *s = (*s >> 1) ^ (*s & 1 ? 0x80200003u : 0);
      return b;
  }
  ```

  **Seeds must be even on 8 lines:** in octal DTR the OCTOSPI clears
  address bit 0 (RM0468 25.4.8: the start address must be even; on the
  hardware also with DQS on), so an odd seed arrives as seed - 1. The
  Nucleo only sends even seeds. Found on the first hardware run: exactly
  the odd seeds failed, as SEED errors, in both directions.

  A PRBS read sends that sequence, so only reads can go wrong. A PRBS
  write is compared byte by byte in the Au, so only writes can go wrong; the
  result is in the status bytes (no echo, no DRQ; the data is also stored,
  so a loop read shows what arrived).

- **Set input delay** (`0xD0`, for calibrating writes): sets an IDELAY
  tap (0..31, 78 ps each) on the Au's IO inputs or on its CLK input, i.e.
  where it samples instructions and write data. A data tap makes it sample
  earlier in each transfer, a CLK tap later (and the read data and DQS go
  out later with it). The address carries the tap in bits 12..8, the lines
  in bits 23..16 (bit n = IOn, 0 = all), and bit 24 = 1 for CLK (then the
  lines are ignored); bit 0 can't be used (see the even seeds above). No
  data phase (any data is ignored). The taps are loaded once NCS is high
  again, so the transaction itself still uses the old ones. At power-up
  the lines get `IN_DELAY` (12) and CLK gets `CLK_DELAY` (0).
- **Status read** (no address phase), 29 bytes, big-endian:

  | Bytes  | Meaning                                                    |
  | ------ | ---------------------------------------------------------- |
  | 0..3   | seed of the last PRBS read or write, as the Au received it |
  | 4..5   | bytes checked by the last PRBS write                       |
  | 6..7   | bad bytes in it                                            |
  | 8..9   | index of the first bad byte (`0xFFFF`: none)               |
  | 10     | OR of (received XOR expected): the bad bits                |
  | 11     | `0x5A` (marks a status read)                               |
  | 12..15 | PRBS writes since power-up (wraps)                         |
  | 16..19 | of these, writes with a bad byte (wraps)                   |
  | 20..27 | input delay tap of IO0..IO7, as the IDELAYs report it      |
  | 28     | CLK input delay tap                                        |

  A wrong seed (bytes 0..3) makes nearly every byte bad, which tells a
  corrupted address phase from data errors. The counters are never
  cleared; use differences.

### SDR data (2026-12-11)

The same design also takes SDR data, so the SDR rates can be measured with
the same tools (MDMA, PRBS, autocal, per-line taps) instead of the old
`../nucleo_ospi` design. The opcode says which: the SDR read/write opcodes
are the usual flash ones (as in `../nucleo_ospi`), PRBS and status got new
ones. `0xD0` has no data phase and works in both modes. On the Nucleo:
`s1` (SDR) or `s2` (SDR with the OCTOSPI's sample shift), `s0` = DTR.

| Transaction          | 1 line | 4 lines | 8 lines |
| -------------------- | ------ | ------- | ------- |
| read                 | `0x03` | `0x6B`  | `0x8B`  |
| write                | `0x02` | `0x32`  | `0x82`  |
| loop read            | `0x13` | `0x7B`  | `0x9B`  |
| loop write           | `0x12` | `0x42`  | `0x92`  |
| PRBS write (+ seed)  | `0xE1` | `0xE4`  | `0xE8`  |
| PRBS read (+ seed)   | `0xF1` | `0xF4`  | `0xF8`  |
| status read          | `0x51` | `0x54`  | `0x58`  |

- Per CLK cycle: 8 lines 1 byte, 4 lines a nibble (high first), 1 line 1
  bit. Dummy cycles, buffers, PRBS data and status are the same as DTR.
- Writes: the Nucleo (DHQC off in SDR) changes IO at the falling edge,
  the Au samples at the rising edge (IDDR Q1) and processes the sample one
  falling edge later, as DTR data. So the padding is needed too: 1 byte on
  every width (any length is fine in SDR).
- Reads: each cycle's value goes out at the falling edge and stays for the
  whole cycle (both ODDR inputs the same). Without the sample shift the
  Nucleo samples it at the next rising edge (half a cycle, as DTR), with
  `s2` at the falling edge after that (a whole cycle), plus its delay
  block either way. No DQS in SDR (`q` is ignored).
- Calibrate SDR on its own (`autocal.py --data sdr` or `--data sdr-shift`):
  the read window and the write taps differ from DTR.
- `quicktest_sdr.sh`: bring-up at 10 MHz, every width, `s1` and `s2`.
- Simulation (`sim.sh`): 24 SDR rounds (every width, with and without the
  sample shift: normal, loop, PRBS + status, 4 KB loop, NCS glitches),
  then DTR again; 48 rounds, 0 errors. Build: I/O timing unchanged (write
  su/hold 0.146/0.186 ns at 100 MHz, tco 3.43..9.13 ns), sck_int 1.01 ns
  at 100 MHz.

#### SDR on hardware (2026-12-11)

Same wiring as the DTR "Fifth run" (GND twisted with IO3, CLK, IO1, IO4,
IO0, IO7, IO5), MDMA `u3,b2,x32,a2`, 8 lines, 256-byte transfers.

- DTR first, on the new bitstream and firmware: `quicktest_u3.sh` 0 bad at
  10/75/80/90 MHz, transfers/s as before. No regression.
- `quicktest_sdr.sh`: 0 bad for `s1` and `s2` on 1, 4 and 8 lines (loop,
  PRBS read, PRBS write) at 10 MHz. CLK runs continuously: the TIME
  ideal is the SDR cycle count (8 lines, 256 bytes: write 8 + 257 cycles
  = 26.5 us, read 8 + 8 + 256 = 27.2 us) with the same ~1 us fixed
  excess as DTR.
- **`s1` (no sample shift) doesn't work at speed:** at 80 MHz no `y`
  at all is clean at `k1`. The Nucleo samples half a period after the
  Au sends, the Au's clock-to-out plus the wires is longer than that, and
  the delay block can't make up the rest. `s2` adds the half period.
- **`s2` (sample shift) works up to 140 MHz**, the firmware's maximum and
  the DS13313 SDR rating (140 MB/s on the bus):

| CLK     | `autocal.py` run          | counts  | `k` | reads clean (all replays) | `y`  | write taps                    | loop MB/s |
| ------- | ------------------------- | ------- | --- | ------------------------- | ---- | ----------------------------- | --------- |
| 80 MHz  | autocal_20261211_153143   | full    | 1   | y1..y128 (all)            | y64  | `j0,i0` (all clean)           | 35.5      |
| 100 MHz | autocal_20261211_160100   | full    | 2   | y19..y118                 | y68  | `j0,i15`                      | 39.1      |
| 110 MHz | autocal_20261211_165546   | reduced | 2   | y41..y128                 | y84  | `j0,i15`                      | 40.6      |
| 120 MHz | autocal_20261211_165546   | reduced | 2   | y56..y128                 | y92  | `j0,i15`                      | 42.1      |
| 130 MHz | autocal_20261211_165546   | reduced | 2   | y66..y128                 | y97  | `j0,i15`                      | 43.2      |
| 140 MHz | autocal_20261211_171304   | full    | 2   | y83..y123                 | y103 | `j0,i13:89,i11:2,i15:54,i14:20` | 44.3    |

  Full counts: 20,000,000 loop transfers and 5,000,000 PRBS writes, then
  `y` ±2 and `j` +2 margins (all clean). Reduced: 2,000,000 and 500,000,
  no margins (the "Quick recalibration" counts plus `--auto-reads 200`).
  All 0 bad. 140 MHz first passed with reduced counts too
  (autocal_20261211_170828: y83..y128, y105, IO1 `i12`); the full-count
  run's harvested replays found the window's late edge (y124) and IO1's
  write edge at `s23`. The 100 MHz run was stopped after 100 MHz, so it has no
  `report.md`; its result is in `autocal.log`. Loop MB/s is the 256-byte
  loop rate (write + read): DTR at 90 MHz does 47.1, so at this length
  the per-transfer overhead hides most of the bus rate.

  `-i` settings (add `u3,b2,x32,a2`):
  `f100,s2,q0,l8,k2,y68,j0,i15`, `f120,s2,q0,l8,k2,y92,j0,i15`,
  `f140,s2,q0,l8,k2,y103,j0,i13:89,i11:2,i15:54,i14:20`.

- **Reads:** the window's early edge moves up about 15-20 `y` per 10 MHz
  at `k2`; its late edge is beyond `y128` from 110 MHz on, so there is
  margin on that side. At `k1` the sweep is too short from 110 MHz
  (`autocal.py --k`). IO6 sets the early edge up to 130 MHz (13-22 `y`
  behind the other lines: IO6 has no GND twist), IO2 at 140 MHz.
- **Writes:** in SDR the Au samples half a period after the Nucleo
  changes the data, so up to 130 MHz every line is clean over the whole
  `s0..s31`. At 140 MHz the first real edges show, at the late end: IO1
  `s0..s23`, IO0 and IO3 `s0..s26`, IO7 `s0..s27`, IO5 `s0..s29`, the
  others `s0..s31`.
- **Two calibration fixes were needed for SDR**, both about the CLK tap
  `j` (`s < 0`). It delays the Au's read data as well, and without DQS
  the Nucleo doesn't follow it:
  - from about `j20` at 100 MHz the status reads failed. The write
    sweep then showed every line failing at the same `s` (a read edge,
    not a write edge), and harvesting there stopped `autocal.py` with
    "setting the Au's taps failed". `loop_test.py --wauto` now uses only
    `s >= 0` in SDR.
  - at 140 MHz `j31` (2.4 ns of a 7.1 ns period) also broke the Au's
    instruction sampling: the next `0xD0` was lost, the Au stayed at
    `j31`, and every `s` failed, although writes at `j0 i15` were clean
    (1000 at 140 MHz, 100,000 at 135). The firmware's `cw<n>` now skips
    `s < 0` in SDR (no line for them, blank in the map).
- Static timing at 140 MHz (slow corner) shows negative internal slack
  (-0.42 ns on the DTR half-cycle write paths, which SDR doesn't use;
  -0.35 ns from `sdr` to the loop buffer's read address), already -0.14
  ns at 130 MHz. The hardware passes anyway: real silicon on the bench is
  faster than the slow corner.
- Compared with the old SDR result (`../nucleo_ospi`, `f100 s1 y80`,
  measured with the HAL's byte access, which stalls CLK): with a
  continuous clock SDR reaches 140 MHz, but DTR at 90 MHz still moves
  more data (180 MB/s on the bus).

## Design

Only `src/ospi_peripheral.sv` differs from `../nucleo_ospi` in substance;
`alchitry_top.sv` adds the DQS pin and the IDELAY reference clock.

- **I/O cells.** CLK drives a BUFIO for the I/O cells and a BUFR for the
  fabric logic (falling edge only), as before. The I/O registers become DDR:
  - inputs: IDELAYE2 (`VAR_LOAD`) -> IDDR in `SAME_EDGE` mode. At each rising
    edge it gives that edge's sample and the falling edge's before it; the
    fabric keeps the rising sample for one more cycle, so it gets both
    transfers of a cycle together, one falling edge later.
  - outputs: ODDR in `SAME_EDGE` mode on the inverted BUFIO clock: at a
    falling edge it takes both transfers of a cycle and sends the first
    right away, the second at the next rising edge.
  - the tristate registers stay SDR (one cycle early on, off with NCS).
  - DQS: one more ODDR + tristate register, so it has the same path as the
    data: low in the cycle before the data (preamble), then high with the
    first transfer of each cycle and low with the second. The data lines
    send `FF` in the preamble cycle (until 2026-12-07 they sent the
    previous read's last two bytes, which made byte 0 depend on the
    previous transfer).
- **Buffers.** Two 128 x 8 distributed RAMs per direction (even and odd
  bytes), so an 8-line cycle reads or writes two bytes at once: transmit
  (what a read returns) and receive (the first 256 bytes of a write, for
  the serial echo). Loop reads come from the **loop buffer** (since
  2026-12-09, before that from the receive buffer, 256 bytes): two 2048 x 8
  block RAMs (even / odd, 2 RAMB18), 4096 bytes, written by every write,
  both ports on the falling edge. Block RAM needs two changes against the
  distributed RAM: writes go through a register first (the bytes completed
  at f_(n+1) reach the RAM at the next falling edge, so the half-cycle path
  from the IDDRs ends at a flip-flop; the last write of a transaction is
  done at f_0 of the next one), and reads are synchronous (the RAM reads at
  the address `rd_addr` gets at that edge, so the bytes are ready at the
  next load; no reads while a write is in progress or at that f_0, so a
  read and a write never meet at one address). A loop write longer than
  4096 bytes keeps the first 4096, a longer loop read wraps.
- **IDELAY.** CLK reaches the IDDRs through BUFIO about 2.3 ns later than the
  data, and with DHQC the Nucleo changes the data only a quarter period after
  each edge: in the timing model the write hold check fails above ~90 MHz
  without help. So every IO input has an IDELAYE2 (78 ps per tap, plus
  about 0.7 ns of its own), and so does CLK, before its BUFIO and BUFR:
  what counts is the difference. The power-up taps (`IN_DELAY` = 12 on the
  data, `CLK_DELAY` = 0) centre the window in the timing model, the same
  point as the earlier data-only IDELAY at tap 5. On the hardware the
  window is elsewhere (writes want a later sample, see "Write calibration"
  below), so all IDELAYs are in `VAR_LOAD` mode and opcode `0xD0` changes
  them at run time (`cw<n>` in the Nucleo). They are loaded from the
  100 MHz clk domain: the new tap and line mask are set in the CLK domain,
  a toggle is synchronised to clk, and the load happens once NCS is high
  (CLK stopped, so tap and mask are stable). `VAR_LOAD` ignores
  `IDELAY_VALUE`, so the power-up taps are loaded 2.55 us after the
  IDELAYCTRL reports `RDY` (since 2026-12-12; before, 2.55 us after
  configuration, which could be before the MMCM had locked); Vivado still times the paths at `IDELAY_VALUE`, so the
  timing table below is for the power-up taps. The IDELAYs need an
  IDELAYCTRL with a 200 MHz reference clock: an MMCM in `alchitry_top.sv`
  (100 MHz x 10 / 5).
- NCS handling (async preset, glitch filter) is unchanged.

**LEDs (2026-12-10):** `LED_MODE` in `src/alchitry_top.sv` selects what
the 8 LEDs show: 0 = the status bits (`led_status`: selected, last
read/write, DRQ, buffers), 1 = the last opcode received, **2 = the bus
phases (default)**. In mode 2, each phase has two LEDs:

| phase   | stretched (on for 30 ms after it occurred) | live (brightness = share of time) |
|---------|--------------------------------------------|-----------------------------------|
| write   | `led[7]` | `led[3]` |
| read (dummy cycles + data) | `led[6]` | `led[2]` |
| address (PRBS seed, 32 SDR cycles) | `led[5]` | `led[1]` |
| command (opcode, 8 cycles) | `led[4]` | `led[0]` |

The phases themselves are far too short to see (command ~0.1 us at 80
MHz, a 4 KB data phase ~26 us), hence the stretched LEDs; the live ones
show the mix, e.g. a loop run lights read and write about equally, PRBS
reads only light read, address and command, and a calibration's write
sweep shows the status reads as a dim read LED. `ospi_peripheral`'s
`dbg_phase` (combinational from the SCK domain and NCS) goes through a
2-FF synchroniser in `alchitry_top`; the testbench checks that every
phase shows up and that the live LEDs are off while NCS is high. Build:
I/O timing unchanged (write su/hold 0.146/0.186 ns at 100 MHz, tco
3.43..9.13 ns), sck_int 0.85 ns at 100 MHz (placement). On hardware
(2026-12-10): `quicktest_u3.sh` 0 bad at 10/75/80/90 MHz, timing and
transfers/s as before.

**Code cleanup (2026-12-12):** a good-practice review of the
SystemVerilog, with no change to what the design does on the pins:

- The power-up IDELAY load waits for the IDELAYCTRL's `RDY` (synchronised
  to clk) instead of a fixed 2.55 us after configuration; the MMCM that
  makes the 200 MHz reference can take up to ~100 us to lock.
- The tristate registers use `equivalent_register_removal = "no"` instead
  of `keep` to stay separate (each must be in its own I/O cell).
- Opcode decoding: named loopback opcodes (`OP_LWRITE_1`, ...) and a
  `decode()` function returning a struct, instead of 36 case lines.
- The SCK-domain logic is split into four blocks (phase machine, read data,
  LFSR, PRBS statistics) instead of one.
- `oe_d` has a default; `dbg_phase` and the NCS false paths in
  `alchitry.xdc` document their assumptions.
- `uart_rx`: the synchroniser starts high (no false start bit at
  power-up), has `ASYNC_REG`, and the start bit is checked again at mid-bit.
- SystemVerilog assertions in `ospi_peripheral.sv` (simulation only,
  `` `ifndef SYNTHESIS ``): no pin driven with NCS high, `rx_cnt` within
  the loop buffer, a data phase only ends with NCS, only reads drive the bus.

Checked: `sim.sh` 48 rounds, 0 errors, no assertion failures; the build
has the same 735 sequential cells (names and types) and the same I/O cell
placement as before, 838 instead of 878 LUTs, setup slack +0.146 ns,
hold +0.062 ns. On hardware: the quicktests, calibration and loop tests
pass, and `test_everything.sh` passes all 14 steps (DTR 90 MHz, SDR 140
MHz; a first version's 14th step was the script's own mistake, see below).
Its calibration maps match the 2026-12-11 autocal runs: DTR 90 reads
y42..y71 (y57 recommended), every line's recommended write tap 6+ taps
inside its window; SDR 140 reads y81..y126 at k2 (y103), writes all lines
s0..s26.

First burn-in, `./test_everything_full.sh sdr140 dtr90`
(`burnin_20261212_151627.log`, 18 minutes, all 14 steps pass): per rate
20M x 256 B and 1.25M x 4 KB loop transfers (5.1 GB each way, each), 5M
PRBS reads and 5M PRBS writes, 300 serial lines, all 0 errors. Maps at
autocal's counts: SDR 140 reads y80..y127 (y103), writes s0..s26, the same
as `autocal_20261211_171304`; DTR 90 reads y44..y72 (y57), every
recommended write tap 6+ taps inside its window, IO1 narrowest (s-16..s-2,
set at s-10).

Not changed, because it would change behaviour: in `alchitry_top`'s IDLE
state a serial byte arriving in the same clk cycle as the end of a write
without DRQ (Nucleo `t`) makes that write's echo get skipped.

**A quick write calibration's settings are not usable (2026-12-12):**
`test_everything.sh` first ran a loop test at the taps a plain
`--wcalibrate 1000` chose, at DTR 90 MHz: 3 write errors in 1M, all IO0
bit 0. With 1000 writes per step IO0 looks clean up to s21, but autocal's
write harvesting found it fails above s2 (`autocal_20261211_141142`), and
the plain calibration's middle, s2, sits right on that edge. Use the
`--wcalibrate` maps for the margin picture only; settings come from
`autocal.py`.

## Scripts

| Script                                                                  | What it does                                                                                                  |
| ----------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------- |
| `./build.sh [-t] [-f]`                                                  | Vivado batch build to `vivado/`; `-t` timing, `-f` flash                                                      |
| `./timing.sh`                                                           | slack table for CLK = 50..140 MHz, read clock-to-out, delay window, DQS skew (`timing.tcl`)                   |
| `./flash.sh [-r]`                                                       | load the .bin with the Alchitry loader (`-r`: RAM only)                                                       |
| `./sim.sh`                                                              | xsim testbench `sim/tb_top.sv` (plus the assertions in `ospi_peripheral.sv`)                                  |
| `./serial_test.py -n 100 -i f50,l8,q0,y40`                              | round trip with READ and WRITE checks; `-i` sets up the Nucleo first                                          |
| `./loop_test.py -n 100000 -i f100,l8,q1,y64`                            | loopback test run by the Nucleo without the serial ports (at bus speed only with `u1`); only errors come back |
| `./loop_test.py --mode write -i f60,l8,q1,k1,y79,u1`                    | PRBS test of one direction (`--mode read` / `write`); `--calibrate [N]` finds `y` first                       |
| `./loop_test.py --calibrate --wcalibrate --cal-only -i f70,l8,q1,k1,u1` | calibrate reads (`y`), then writes (the Au's data/CLK input delays)                                           |
| `./loop_test.py --only 4366010 -n 1000 -i ...`                          | replay one transfer on every iteration (firmware `o<n>`)                                                      |
| `./loop_test.py --pcalibrate 10000 --cal-only -i ...`                   | read calibration with crafted buffers; `--pcontext` reads real context around a known failure                 |
| `./autocal.py --rates 75,80,90`                                         | everything: reads, per-line writes, harvesting, verification, margins (see "Everything in one run")           |
| `./autocal.py --data sdr-shift --k 2 --rates 100,140`                   | the same for SDR data with the sample shift (`--k`: delay block tap, more `y` range)                          |
| `./quicktest_u3.sh` (`_u2`, `quicktest.sh`)                             | DTR check at 10/75/80/90 MHz with the recommended settings                                                    |
| `./quicktest_sdr.sh`                                                    | SDR bring-up at 10 MHz: 1, 4, 8 lines, `s1` and `s2`, loop / PRBS read / PRBS write                           |
| `./quicktest_sdr_rates.sh`                                              | SDR check at 100/120/140 MHz with the recommended `s2` settings, then back to DTR                             |
| `./test_everything.sh`                                                  | short regression, DTR 90 + SDR 140 MHz: loop 256 B / 4 KB, PRBS read / write, serial round trip, calibration maps; summary and exit code |
| `./test_everything_full.sh [dtr75 ... sdr140]`                         | burn-in: the same at autocal's counts (20M loop, 5M PRBS each way) at every recommended rate, ~1 hour; `burnin_*.log` |

`serial_test.py -i` takes the Nucleo_OSPI_DTR settings: `f<MHz>`, `l<n>`,
`q<n>` (DQS), `y<n>` and `k<n>` (delay block unit and tap), `d<n>`,
`w<n>` (warmup read length, see below), `e<n>` (write data), `u<n>` (`u1`: 32-bit
FIFO access by the CPU, fewer CLK stalls than `u0` but not none; `u2`/`u3`:
MDMA, see "Correction: `u1` stalls CLK too"), `b<n>` (MDMA bursts), `i<n>` (the Au's input delay tap
on all data lines, 0..31) and `j<n>` (its CLK input delay tap, 0..31); the positional form is `f,l` (`-i 50,8`). `s<n>` is the data
mode: `s0` DTR, `s1` SDR, `s2` SDR with the sample shift (since
2026-12-11, "SDR data"; DTR needs the sample shift off). The Nucleo keeps
every setting until it resets, `s<n>` too: after SDR runs (`autocal.py
--data sdr-shift` leaves it in SDR) put `s0` in `-i` for DTR.

Each test line starts with its 6-digit number, so `--start <n>` (number
of the first line) selects the data: `--start 25200` gives the IO1 pattern
that sets the late edge at 110 MHz ("Data patterns matter" below).
`--random` replaces the printable ramp after the number by pseudo-random
bytes (all values but 0x0A), the same for the same `--seed` and line
number, so a failing line can be repeated with `--start`.
With `e1` in `-i` the Nucleo writes back the bytes it just read instead
of its fox text, so `--random` data goes through the write path too (the
WRITE check compares the Au's echo with the Nucleo's "TX:" line).

### `loop_test.py`: loopback at bus speed

`serial_test.py` is limited by the serial ports: about 0.1 s per line,
mostly the Nucleo printing its "TX:"/"RX:" hex at 115200 baud. In
`loop_test.py` the Nucleo does the test itself (`r<n>` in
Nucleo_OSPI_DTR): per transfer it writes pseudo-random data with a loop
write, reads it back with a loop read and compares. Only error lines, a
progress line per second and a summary come back, so a run goes at bus
speed, many thousands of transfers per second instead of about 10. It
tests the OCTOSPI link only; `serial_test.py` still covers the whole path
from the PC through the Au's serial port.

- `-i` takes the same settings as `serial_test.py`; `--length` (even,
  2..256, default 256) is the bytes per transfer, `--seed` selects the
  data (transfer i gets the same data for the same seed and length).
- On a mismatch the Nucleo reads a second time. `READ`: the second read
  was right. `WRITE`: both reads returned the same wrong data: the Au stored
  it wrong, or a read error that repeats exactly because the second read
  sends the same bytes. On hardware the latter was common (SDR 100 MHz
  `y20`/`y40`: "WRITE" errors that a larger `y` removed), so treat the
  class as a hint. `READ2`: both reads wrong, differently. `XFER`:
  the OCTOSPI transfer failed (HAL error), with the step that failed
  (`command`, `write: FIFO wait`, `read: TC wait`, ...) and the
  OCTOSPI's `SR` at that moment.
- `--only T` repeats transfer T (its data for this seed) on every
  iteration, to test one pattern that failed in a long run. A pattern
  that fails rarely in random data usually fails on every replay, so a
  `y` or tap change shows its effect within 1000 transfers.
- Each error line has the number of wrong bytes, the first one, and the
  bits that were wrong (ORed over all bytes), which the script turns into
  IO lines for 4 and 8 lines. `--dump` adds the bytes read, written and
  read again, in hex.
- `--max-errors` (default 100) stops a run that fails everywhere; Ctrl-C
  stops it and still prints the summary.
- `--mode read` / `--mode write` test one direction only, with the PRBS
  opcodes (see "PRBS" above; the seed of each transfer goes in the address
  phase). `read`: errors are `READ`, or `SEED` when the Au's status shows
  it got another seed. `write`: the Au checks and the Nucleo reads its
  status after each transfer; errors are `WRITE`, `SEED`, or `STATUS` (no
  two status reads agreed).
- `--calibrate [N]` first sweeps `y1`..`y128` at the current `k` with N
  PRBS reads per `y` (default 1000) and sets `y` to the middle of the
  longest clean run; it prints a map (`.` clean, `1`-`9` bad transfers,
  `#` 10 or more). `--cal-only` stops after that. Writes don't depend on
  `y`, so this is a pure read calibration.
- `--wcalibrate [N]` does the same for writes (`cw<n>` in the Nucleo): for
  each skew s = data tap - CLK tap from -31 to 31 (s >= 0: data tap s, CLK
  tap 0; s < 0: data tap 0, CLK tap -s; larger s = earlier sample) N PRBS
  writes (default 1000), each followed by a status read whose bad bits
  give the IO lines that failed. Each line gets its own clean run of s and
  its middle; CLK gets minus the earliest middle and each line's data tap
  its middle plus that (per-line deskew, as `i0,j17,i2:fe,i4:30` was found
  by hand). The script prints a map for all lines and one per line, and
  the result as `-i` settings. Use 10,000 or more per s: with 1000, errors
  at 1e-4 and below don't show and the edges look too wide. The Nucleo reads the Au's
  write counters (status bytes 12..19) after every 100 writes, so the
  writes go back to back; writes the Au didn't count (opcode or seed lost)
  are bad too. The status reads need working reads, so with both options
  `--calibrate` runs first.
- `--pcalibrate [N]` sweeps `y` like `--calibrate`, but reads crafted
  buffers instead of PRBS (`cp<n>` in the Nucleo). The Nucleo stores each
  buffer with a loop write and reads it back N/12 times per `y`, so the
  Au needs nothing new. There are 12 buffers: 8 of crosstalk and
  isolated-pulse chunks (every line as victim, both levels, every other
  line as the odd aggressor), and 4 generic ones (PRBS7 per line, the
  same inverted, `00/FF` and `55/AA` toggling with walking 1s/0s, long
  runs then one transition). The map gets one extra row per IO line (bad
  reads per line). It runs after `--calibrate` / `--wcalibrate`, because
  the buffers go in with writes. See "Pattern calibration" below for why
  it didn't do better than PRBS.
- `--pcontext CTX` (with `--pcalibrate`, firmware `g...`): read the real
  bytes around the IO1 crosstalk failure (seed 1 transfer 4366010, byte 171) in 4 random surroundings instead. `L` = ±L bytes (171+ = the whole
  transfer), `B:A` = B bytes before and A after, `B:A:K` = and byte 171+K
  inverted, `B:A:K:M` = only the lines in hex mask M flipped. Used to find
  out which part of the data the failure needs.
- `--mode loopprbs`: the loopback test (loop write + loop read, no address
  phase) with the bytes the PRBS tests use for each transfer; tells a data
  pattern problem from one of the PRBS framing.
- Add `u1` to `-i` for 32-bit FIFO accesses in the Nucleo; without it
  (`u0`) the HAL's byte-by-byte access stalls CLK between data cycles and
  the test doesn't run at bus speed (see "PRBS tests and a continuously
  running clock"). `u1` still stalls CLK, mostly in reads; `u2` (MDMA,
  with the defaults `b2 x32 a2`) keeps CLK running in both directions up
  to 90 MHz: see "Correction: `u1` stalls
  CLK too" and "MDMA reads with 32-byte requests".

The testbench first checks the input delay opcode (power-up taps in the
status, PRBS writes at taps 0, 12, 24 and 5, per-line masks, no serial
output or DRQ), then runs the serial_test.py sequence for 1, 4 and 8 lines,
without and with DQS:

- the controller model writes a quarter cycle after each edge (DHQC), with
  the padding cycle,
- reads without DQS are sampled half a cycle after the Au sends them, reads
  with DQS a quarter cycle after each DQS edge,
- a loopback round per width (loop write, two loop reads, nothing on the
  serial port, no DRQ), 256 bytes for 8 lines,
- a PRBS round per width without and with DQS, plus one of 196 bytes with
  seed 0: PRBS read against a reference LFSR in the testbench, a clean PRBS
  write and one with two bad bytes, each followed by a status read (seed,
  counts, first bad byte, bad bits, counters), and a loop read of what the
  bad write stored; nothing on the serial port, no DRQ,
- PRBS writes with 10 seeds that failed on hardware (2026-12-07; there it
  was the stalled clock, not the logic),
- a 196-byte read and 256-byte write round fills the echo FIFO, and a last
  round puts NCS glitches in a read and a write.

All 20 rounds pass (with the unisims IDDR/ODDR/IDELAY models). The
controller model doesn't clear address bit 0 as the real OCTOSPI does in
octal DTR, and its CLK never stalls.

## Timing (from `timing.sh`)

The routed design meets all constraints at 100 MHz. Writes (Nucleo -> Au,
with the DS13313 DHQC timing and +-0.5 ns wire skew) and the logic clocked
by CLK, worst slack in ns:

| CLK     | write setup | write hold | sck internal |
| ------- | ----------- | ---------- | ------------ |
| 50 MHz  | 2.65        | 2.69       | 6.12         |
| 75 MHz  | 0.98        | 1.02       | 2.79         |
| 100 MHz | 0.15        | 0.19       | 1.12         |
| 110 MHz | -0.08       | -0.04      | 0.66         |
| 125 MHz | -0.35       | -0.31      | 0.12         |
| 140 MHz | -0.57       | -0.53      | -0.31        |

(With the PRBS opcodes, the input/CLK delay opcode and the CLK IDELAY,
power-up taps. The PRBS write check is pipelined: the IDDR data arrives
half a period before the falling edge that processes it, and a compare
plus counter in that half period cost 1.2 ns of slack. The tap bytes in the
status lowered sck internal by 0.35 ns at 100 MHz. The CLK IDELAY's own
spread between corners cost about 0.75 ns of write window: setup + hold
was 1.05 ns at 100 MHz with the data IDELAY only.) Since 2026-12-09 the
opcode is stored at f_7 and decoded at f_8, and a PRBS seed is stored at
f_39 and loaded into the LFSR at f_40 (the mask 0 = all lines of `0xD0` is
expanded in the clk domain), so DUMMY must be at least 3. Before that these
were the worst sck internal paths (IDDR at a rising edge -> 2..4 LUTs -> the
falling edge after it, half a period); now they have 1.5..2.1 ns at
100 MHz, and the worst is the write data into the receive buffer (IDDR ->
1 LUT -> distributed RAM, also half a period), at 0.89 ns. With the 4 KB
loop buffer (2026-12-09; the table has its numbers, I/O unchanged) that
path has 1.20 ns (placement), the worst is the PRBS compare register
(IDDR -> 1 LUT -> `cq_d1`, half a period) at 1.12 ns, the loop buffer's
write register 1.28 ns; the block RAM paths are full-period: 2.76 ns into
the read address (`rd_addr_nx`), 3.84 ns from the RAM to the read
registers. Each step of s (one tap)
moves the sample point 78 ps. The read clock-to-out is 3.44..9.13 ns now
(was 3.19..8.30), the CLK IDELAY's own delay; DQS moves with the data.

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
90 MHz with DQS (`q1 k1 y64`, reads and writes) is clean (2 x 10000), after
adding a GND wire twisted with IO3; 100 MHz without DQS
and 110 MHz with DQS pass long runs with "ramp" data only ("Random data"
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

| CLK    | lines   | DQS  | delay                           | result                                     |
| ------ | ------- | ---- | ------------------------------- | ------------------------------------------ |
| 10 MHz | 1, 4, 8 | `q0` | `y0`                            | 20/20 each: format confirmed               |
| 10 MHz | 4, 1    | `q1` | `y0`                            | READ fails: edge-aligned DQS needs a delay |
| 10 MHz | 8       | `q1` | `y64 k1`                        | 100/100: DQS polarity/preamble confirmed   |
| 50 MHz | 8       | `q0` | `y0` / `y16` / `y32..y128` `k1` | 0/50, 35/50, 50/50                         |
| 75 MHz | 8       | `q0` | `y0..y128` `k1`                 | all fail, READ only (see below)            |
| 75 MHz | 8       | `q0` | `k2` `y32` / `y48` / `y64`      | 0/50 each (too early)                      |
| 75 MHz | 8       | `q0` | `k2` `y80`                      | 39/50 (early edge)                         |
| 75 MHz | 8       | `q0` | `k2` `y84..y104`                | 100/100 each                               |
| 75 MHz | 8       | `q0` | `k2` `y108` / `y112` / `y128`   | 98/100, 23/50, 0/50 (too late)             |

75 MHz without DQS (`q0`), tap `k1`: every `y` from `y0` to `y128` fails,
and only the reads fail (writes and the serial echo are fine). The read
errors show the Nucleo samples too early:

- READ byte 0 is always 0xFF: the Nucleo samples the preamble, the cycle
  before the data, in which the Au already drives the bus but with 0xFF.
- The other bytes contain bits of the byte before them.

So the delay has to be longer than `y128` gives at tap 1. Tap `k2` gives
about twice the delay for the same `y`, and with it reads pass from `y84`
to `y104` (centre about `y94`).

Press the Au reset button before a sweep, and again after a sweep that
fails everywhere (a failed exchange can leave the Au stuck).

#### 100 MHz, 8 lines, `q0`, `d8`

| Au outputs          | delay                                          | lines 1..99 OK (line 0 always fails) |
| ------------------- | ---------------------------------------------- | ------------------------------------ |
| SLEW FAST, DRIVE 16 | `k2` `y80..y112`                               | ~0: byte 64 reads F7/FD              |
| SLEW FAST, DRIVE 8  | `k2` `y88..y104` / `y112`                      | 23..25 / 80                          |
| SLEW SLOW, DRIVE 8  | `k2` `y100..y108` / `y112`                     | ~59 / 80 (byte 64 = F7)              |
| SLEW SLOW, DRIVE 8  | `k2` **`y116`**                                | **99/100**                           |
| SLEW SLOW, DRIVE 8  | `k2` `y120` / `y124` / `y128`                  | 92 / 33 / 0 (too late)               |
| SLEW SLOW, DRIVE 8  | `k3` `y72` / `y76` / **`y80`** / `y84` / `y88` | 58 / 73 / **99** / 84 / 0            |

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

| delay `k1`   | lines OK (of 100, line 0 always fails) |
| ------------ | -------------------------------------- |
| `y16`        | 3 (too early)                          |
| `y32`        | 81 (byte 64 = F7, as with `q0`)        |
| `y48`, `y64` | **99** each                            |
| `y80`        | 98 (one late-side bit)                 |
| `y96..y128`  | 0 (too late)                           |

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

| CLK     | lines   | DQS  | delay     | length | result                     |
| ------- | ------- | ---- | --------- | ------ | -------------------------- |
| 10 MHz  | 1, 4, 8 | `q0` | `y0`      | 64     | 20/20 each                 |
| 10 MHz  | 8       | `q1` | `k1 y64`  | 64     | 99/100 (line 0, see below) |
| 100 MHz | 8       | `q0` | `k2 y116` | 196    | **1000/1000**              |
| 100 MHz | 8       | `q0` | `k2 y116` | 64     | **1000/1000**              |
| 110 MHz | 8       | `q1` | `k1 y60`  | 196    | **100/100**                |

With the Nucleo reflashed (2-byte warmup read), line 0 passes at 100 and
110 MHz, but still failed at 10 MHz with DQS. Nucleo_OSPI_DTR's `w<n>`
sets the warmup length (even, 0..196, `w0` = off); with it:

| CLK     | DQS  | delay    | warmup | line 0       |
| ------- | ---- | -------- | ------ | ------------ |
| 10 MHz  | `q1` | `k1 y64` | `w0`   | fails        |
| 10 MHz  | `q1` | `k1 y64` | `w2`   | fails        |
| 10 MHz  | `q1` | `k1 y64` | `w196` | OK (100/100) |
| 110 MHz | `q1` | `k1 y60` | `w0`   | fails        |
| 110 MHz | `q1` | `k1 y60` | `w2`   | OK           |

So the warmup is needed at every rate, and 2 bytes is too short at 10 MHz
with DQS. The default is now `w196` (one full read, once per setup). The
earlier 10 MHz `q1` 100/100 was probably with firmware from before the full
OCTOSPI reset in `set_clk`.

With `w196` as the default, line 0 included: 10 MHz `q1 k1 y64` **100/100**,
100 MHz `q0 k2 y116` 196 bytes **1000/1000**, 110 MHz `q1 k1 y60` 196 bytes
**1000/1000**.

Long runs, 196-byte lines:

| CLK     | DQS  | delay     | result                                                            |
| ------- | ---- | --------- | ----------------------------------------------------------------- |
| 110 MHz | `q1` | `k1 y60`  | **10000/10000** (< 3e-4 per line, 95%)                            |
| 110 MHz | `q1` | `k1 y52`  | **10000/10000** lines 0..9999, **10000/10000** lines 20000..29999 |
| 100 MHz | `q0` | `k2 y116` | 2 fails in ~1900 lines (lines 938, 1878), stopped                 |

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
first); it is 0 again. (Since 2026-12-10 that is `LED_MODE = 1`; see
"LEDs" under "Design".)

### Random data (2026-12-06)

`serial_test.py --random` fills each line after its number with
pseudo-random bytes (all values but 0x0A; `--seed`). With DQS, `k1`,
200-1000 lines per setting:

| CLK     | `y` tried  | result                                                                      |
| ------- | ---------- | --------------------------------------------------------------------------- |
| 110 MHz | 32..52     | best 178/200 (`y40`); `y52` failed 30 of 51 lines                           |
| 100 MHz | 40, 52, 64 | 178, 185, 81 of 200                                                         |
| 90 MHz  | 48, 64     | 195, 199 of 200                                                             |
| 80 MHz  | 56..104    | `y64..y80` 200/200 on seed 1, but seed 2: `y72` and `y80` fail 1-2 per 1000 |
| 70 MHz  | 72..128    | `y88`, `y104` 1000/1000; `y72` 999, `y112` 997                              |

Long run: **70 MHz `k1 y96`, seed 3: 10000/10000** (140 MB/s).

These were all with the Ft board stacked between the Au and the Br; the
75 MHz results below are without it.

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

| CLK     | `y`         | lines | WRITE failures                                            | READ failures |
| ------- | ----------- | ----- | --------------------------------------------------------- | ------------- |
| 10 MHz  | `y0` (`q0`) | 20    | 0                                                         | 0             |
| 70 MHz  | 96          | 1000  | **0**                                                     | **0**         |
| 100 MHz | 52          | 438   | **0**                                                     | 29            |
| 110 MHz | 52          | 1000  | 3 (bytes 21, 21, 109: `10`->`30`, `28`->`38`, `08`->`18`) | ~590 lines    |

So writes have more margin than reads (the H7 drives, with DHQC, and the
Au samples in the middle of each transfer), but at 110 MHz random data
finds failures there too. 70 MHz is clean in both directions.

#### 75 MHz, Br directly on the Au (2026-12-06)

The unused Ft board between the Au and the Br was removed, so the signals
pass one connector pair less. Then, `q1 k1 e1 --length 196 --random`
(reads and writes with random data, 196-byte lines):

| `y` | seed | lines | result                                                                                        |
| --- | ---- | ----- | --------------------------------------------------------------------------------------------- |
| 72  | 3    | 1000  | 998: READ bytes 164 (`02`->`0a`) and 180 (`00`->`08`), IO3 read 1 (ground bounce, see 80 MHz) |
| 84  | 3    | 10000 | **10000/10000**                                                                               |
| 96  | 3    | 1000  | 1000/1000                                                                                     |
| 104 | 3    | 1000  | fails (late side)                                                                             |
| 88  | 2    | 10000 | **10000/10000** (150 MB/s)                                                                    |

Window about `y76..y100`, centre `y88`. At 70 MHz (with the Ft board) the
failing points were 40 steps apart (`y72`, `y112`), here 32 (`y72`,
`y104`), with 3 times longer lines: about what the higher rate alone
explains, so this does not show that removing the Ft board helped.

#### 80 MHz, Br directly on the Au (2026-12-06)

Same settings (`q1 k1 e1 --length 196 --random`):

| `y` | seed | lines | result                                                                             |
| --- | ---- | ----- | ---------------------------------------------------------------------------------- |
| 77  | 2    | 1000  | 999: line 823 byte 104 `02`->`0a` (`f7 02 f2`): ground bounce on IO3               |
| 80  | 2    | 1000  | **1000/1000**                                                                      |
| 84  | 2    | 1000  | 999: line 667 byte 124 `ef`->`ff` (`10 ef d2`): short low pulse on IO4 (late side) |
| 80  | 3    | 10000 | fails at line 226 byte 180 `00`->`08` (`f7 00 76`): ground bounce on IO3           |

Seed 2 at `y80` was clean, where it failed 1-2 lines per 1000 with the Ft
board (and 64-byte lines), so the window got a little wider. But it is at
most a few steps wide: ground bounce needs a later sample, the short IO4
pulse an earlier one, and seed 3 still finds a ground-bounce line at `y80`.
80 MHz is not clean for any data with this wiring (but see the next
section).

The seed 3 line 226 failure is the same byte that failed at 75 MHz `y72`:
`f7` -> `00`/`02` (all lines but IO3, or all but IO3 and IO1, fall at
once) makes the low IO3 read 1. That pattern sets the early edge of the
window at both rates.

#### 80 and 90 MHz with an extra GND wire twisted with IO3 (2026-12-06)

One more GND wire, from a free GND pin on the Br to a GND pin on the
Nucleo's Morpho header, twisted with the IO3 wire (an older GND wire nearby
also partly twisted around it). Same settings (`q1 k1 e1 --length 196
--random`):

| CLK    | `y`                | seed | lines          | result                                                                                            |
| ------ | ------------------ | ---- | -------------- | ------------------------------------------------------------------------------------------------- |
| 80 MHz | 80                 | 3    | 1              | line 226 (the ground-bounce line) OK                                                              |
| 80 MHz | 80                 | 3    | 10000          | **10000/10000**                                                                                   |
| 80 MHz | 80                 | 2    | 10000          | **10000/10000**                                                                                   |
| 80 MHz | 48, 56, 64, 72, 88 | 2    | 1000 each      | 1000/1000 each                                                                                    |
| 80 MHz | 96                 | 2    | 1000           | 999: line 667 byte 124 `ef`->`ff`, IO4 short pulse (late side)                                    |
| 90 MHz | 40                 | 2    | 1000           | 997: bytes 121 `f3`->`73`, 39 `fe`->`7e` (IO7), 37 `60`->`61` (IO0): odd bytes, early side        |
| 90 MHz | 48                 | 2    | 1000           | 998: the same two IO7 lines                                                                       |
| 90 MHz | 56, 64             | 2    | 1000           | 1000/1000 each                                                                                    |
| 90 MHz | 72                 | 2    | 1000           | 997: bytes 164 `f9`->`fb` (IO1), 72 `df`->`ff` (IO5), 124 `ef`->`ff` (IO4): even bytes, late side |
| 90 MHz | 60                 | 3    | 2391 (stopped) | 2 failures: line 988 byte 40 `20`->`a0`, line 1035 byte 151 `ff`->`7f`, both IO7                  |
| 90 MHz | 64                 | 3    | 10000          | **10000/10000**                                                                                   |
| 90 MHz | 64                 | 2    | 10000          | **10000/10000** (180 MB/s)                                                                        |

The extra ground did more than fix IO3: at 80 MHz the window went from a
few steps (or none) to at least `y48..y92`, and the late edge moved too
(`y84` failed on the IO4 pulse before, `y88` passes now). More ground
return between the boards lowers the ground bounce for all lines. At
90 MHz the window is about `y52..y68` in 1000-line runs, but over 10000
lines `y60` still fails about 1 in 1000 on IO7, so the long-run window is
only a few steps around `y64`. IO7 is now the slowest line on the early
side; the IO4/IO5 short pulses still set the late side.

#### Choosing `y` for a CLK rate (DQS, `k1`)

DQS comes edge-aligned with the data, so the delay block has to move it a
quarter period, minus a fixed skew. The best `y` found with random data
fits a straight line in the period `T = 1000 / f` (ns):

    y ≈ 10.5 * T - 54  =  10500 / f(MHz) - 54

| CLK     | best `y` measured            | formula |
| ------- | ---------------------------- | ------- |
| 70 MHz  | ~96                          | 96      |
| 75 MHz  | 88                           | 86      |
| 80 MHz  | ~72 (~70 with the extra GND) | 77      |
| 90 MHz  | 64 (also with the extra GND) | 63      |
| 100 MHz | 52                           | 51      |
| 110 MHz | 40                           | 41      |

Within about 5 steps, the resolution of the sweeps (steps of 8). The slope
means one delay block step is about 1 / (4 * 10.5) ns = 24 ps; the offset is
about 1.3 ns of fixed skew between DQS and the data on this wiring. The
formula gives the centre of the window, not that there is a clean one (none
at 100 MHz and up so far). With the extra GND wire the 80 MHz window
widened mostly to the early side, so its centre moved about 7 steps below
the formula; use it as the start of a sweep, not as the answer. The delay block is uncalibrated, so the step
depends on temperature, supply and the chip. Below about 60 MHz it gives
more than the maximum (`y128`), but there the window is wide (10 MHz works
with `y64`). The ramp-data settings at 100-110 MHz (`y60`, `y52`) are higher:
they are the centres of the ramp-data windows.

### Loopback runs with `loop_test.py` (2026-12-06)

`loop_test.py` checks far more data than `serial_test.py` could: 256 random
bytes written and read back per transfer, about 17,800 transfers/s (setup C,
`l8 q1 k1`, seed 1):

| CLK     | `y`   | transfers                   | bad | per transfer | READ / WRITE |
| ------- | ----- | --------------------------- | --- | ------------ | ------------ |
| 80 MHz  | `y56` | 100,000                     | 7   | 7e-5         | 0 / 7        |
| 80 MHz  | `y68` | 100,000                     | 1   | 1e-5         | 0 / 1        |
| 80 MHz  | `y80` | 2 x 1,000,000 (seeds 1, 7)  | 0   | < 1e-6       | 0 / 0        |
| 80 MHz  | `y80` | 48,580,114 (seed 3, 46 min) | 0   | < 6e-8       | 0 / 0        |
| 80 MHz  | `y92` | 100,000                     | 9   | 9e-5         | 6 / 3        |
| 90 MHz  | `y64` | 261,030                     | 47  | 1.8e-4       | 12 / 35      |
| 100 MHz | `y50` | 37,015                      | 51  | 1.4e-3       | 9 / 42       |

**The 80 MHz window is narrow over long runs: about `y72..y88`**, not the
`y48..y92` of the 1000-line runs, which can't see error rates of 1e-5.
`y56`/`y68` fail on IO0/IO7 (early side), `y92` on IO1 (`FD` read as `FF`,
late side); `y80` is the middle. The `y56` failures include transfers
12082, 14362, 52830, 57805 and 96437, the same ones that failed at 90 MHz
`y64`, all classed WRITE. A larger `y` removes them, so they are read
errors (sampling too early) that repeat with the same data: the 90 MHz
errors were probably mostly reads too.

- 80 MHz `y80`: 2 x 256 MB each way without an error (8e9 bits).
- 90 MHz: the "2 x 10000 lines clean" with `serial_test.py` was luck: at
  1.8e-4 per transfer a 10000-line run expects only one or two bad lines.
- Every error is one wrong bit in one byte, spread over IO0, IO1, IO4,
  IO5, IO6 and IO7 (IO0 and IO7 most often, IO2 and IO3 never).
- Most errors were classed WRITE, but that class is not reliable: SDR at
  100 MHz later showed WRITE-classed errors at `y20`/`y40` that went away
  with a larger `y`, which only moves the read sampling. They were read
  errors that repeat exactly, because the second read sends the same bytes
  (`../nucleo_ospi/README.md`, "Delay window at 100 MHz"). So these errors
  may be reads, writes or both.
- They depend on the data: transfers 12082, 12500 and 14362 and 36152
  failed the same way at 90 and at 100 MHz.

At the time this looked like the end: **80 MHz the realistic limit**, 90 MHz
depending on the wiring. The next section shows these runs had CLK stalling
between data cycles, which hides the write limit.

### PRBS tests and a continuously running clock (2026-12-07)

> **Correction 2026-12-09:** `u1` turned out not to keep CLK running either
> (reads stall heavily at every rate, writes a little); the results below
> are with `u1`, a much faster but still paused clock. See "Correction:
> `u1` stalls CLK too" at the end of this section.

The PRBS opcodes (see "PRBS" above) test one direction at a time, which
the loopback test can't. They found two things.

**1. Address bit 0 is cleared in octal DTR.** On the first run exactly the
odd seeds failed, in both directions, as SEED errors: the Au got seed - 1.
RM0468 25.4.8 says the start address must be even in octal DTR (it says
"with DQS disabled"; here it happened with DQS on too). The Nucleo now only
sends even seeds.

**2. HAL_OSPI_Transmit / HAL_OSPI_Receive stall CLK.** They move one byte
per FIFO access, with a timeout check per byte, which is slower than the
bus (80 MHz x 2 bytes). When the FIFO runs empty on a write, or full on a
read, the OCTOSPI stops CLK until the software catches up (RM0468 25.4).
So in every run above, writes went out a cycle or two at a time with pauses
in between, and reads ran continuously only for the first 32 bytes (the
FIFO). How it was found:

- PRBS writes at 80 MHz `y80` failed about 1 transfer in 65, always in
  bytes 2..7, a 0 read as 1 (mostly IO0/IO1). The same transfers failed
  with the same bit at 4, 8, 32 and 256 bytes per transfer, and at 70 MHz
  the bad bytes moved later.
- Loop writes with exactly the same bytes (`--mode loopprbs`, no address
  phase): 100,000 clean. The simulation of the failing seeds was clean too.
- During the 40-cycle instruction + address phase the CPU gets a few bytes
  into the FIFO; those go out back to back, then CLK starts stalling. A
  loop write has only the 8-cycle instruction, so it stalls from the
  first data cycle.
- Nucleo `u1` (32-bit FIFO accesses, far fewer CLK stalls; not none, see
  the correction): the plain
  loopback test at 80 MHz `y80` failed 101 of 384 transfers, errors
  anywhere in the 256 bytes, with the same signature.

Results with `u1` (setup C, `l8 q1 k1`, 256 bytes):

| CLK    | PRBS reads          | read calibration, clean `y` | PRBS writes                |
| ------ | ------------------- | --------------------------- | -------------------------- |
| 80 MHz | `y80` 100,000 clean | `y65..y90` (10,000 per `y`) | ~1 in 4 bad (loopback run) |
| 70 MHz | -                   | `y48..y119` (5,000 per `y`) | 101 bad in 1,339 (7.5e-2)  |
| 60 MHz | -                   | `y30..y128+`                | 100,000 clean              |
| 50 MHz | -                   | `y20..y128+`                | 100,000 clean              |

- **Reads hold at 80 MHz with CLK running continuously** (correction 2026-12-09: `u1` does not keep CLK running, see "Correction: `u1` stalls CLK too"). With 10,000
  reads per `y` the calibration picks `y77` (by hand: `y80`); its clean run
  is still a little wider than the long-run window (`y72..y88`), so use
  20,000 or more for a final setting.
- **Writes with a continuously running clock are limited to 60 MHz** (correction 2026-12-09: `u1` does not keep CLK running, see "Correction: `u1` stalls CLK too") with
  this Au design. The errors are single bits, almost always 0 read as 1,
  mostly IO0/IO1, anywhere in the transfer. Reads have `y` (centred by
  calibration); write sampling in the Au was a fixed IDELAY (`IN_DELAY` = 5
  taps, from the timing model, never measured). See "Write calibration"
  below.
- With `u1` the throughput is limited by the CPU, not the bus: about 20-23
  MB/s one way. The full 160 MB/s at 80 MHz would need DMA (MDMA).

#### FIFO threshold 16 and stall counters (2026-12-09)

Does `u1` really keep CLK running? The Nucleo firmware now uses a FIFO
threshold of 16 bytes (`u1` moves four 32-bit words per FIFO check instead
of one) and counts stalls: `r<n>` prints, before `END`,

```
FIFO: write empty <transfers> (<polls>), read full <transfers> (<polls>)
```

(FLEVEL 0 seen during a write / 32 during a read, sampled once per 16
bytes; details in the Nucleo_OSPI_DTR README, "FIFO threshold 16 and stall
counters"). `loop_test.py` shows it as `Nucleo FIFO: ...`. 100,000 loop
transfers at the recommended settings:

| CLK    | write empty   | read full       |
| ------ | ------------- | --------------- |
| 80 MHz | 86 (0.09 %)   | 121 (0.12 %)    |
| 90 MHz | 108 (0.1 %)   | 53,691 (54 %)   |

- **80 MHz: CLK runs continuously in both directions**; the ~0.1 % are
  interrupts delaying the loop now and then. So all `u1` results at 80 MHz
  (calibration, 20M loop, 5M writes) were with a continuous clock.
  **Wrong:** these counters sample too rarely and miss the stalls; timing
  the data phases showed `u1` stalls at every rate, see the next section.
- **90 MHz: writes continuous, reads not.** A `DR` read blocks until the
  value is back, and 5 blocking reads per 16 bytes take longer than the
  bus's 89 ns; CLK pauses briefly in about half the read data phases. The
  90 MHz read and loop results may be a little optimistic (pauses let the
  lines settle); a continuous clock on reads at 90 MHz needs MDMA.
  (Correction: writes weren't continuous at 90 MHz either; MDMA gives
  continuous reads at 90 MHz with 32-byte requests; see the next two
  sections.)
- `quicktest.sh` (the four steps of "Checking a change without
  recalibrating") ran clean with the threshold-16 firmware at 10/75/80/90
  MHz; the transfer rate is ~64,000/s at all three high rates (per-transfer
  overhead, not the bus).

#### Correction: `u1` stalls CLK too (2026-12-09)

The Nucleo got MDMA data phases (`u2`, `u3` = the same without CPU polling
during the transfer, `b<n>` = MDMA bursts, default `b2`) and a `TIME:`
line in `r<n>`: every data phase of 32+ bytes timed with the CPU's cycle
counter, as the excess over the ideal bus time. Stalls grow with the
length, fixed overhead doesn't, so the stall time is the excess of
254-byte transfers minus that of 62-byte transfers (writes 256/64 bytes).
100,000 loop transfers each, the recommended settings per rate:

| stall per extra 192 bytes | 75 MHz   | 80 MHz   | 90 MHz   |
| ------------------------- | -------- | -------- | -------- |
| `u1` write                | +117 ns  | +196 ns  | +329 ns  |
| `u1` read                 | +1098 ns | +1146 ns | +1282 ns |
| `u3 b2` (MDMA) write      | -5       | -22      | -5       |
| `u3 b2` (MDMA) read       | 0        | +153     | +169     |

- **`u1` reads stall heavily at every rate**: the CPU empties the FIFO at
  only ~80 MB/s, half the bus rate. `u1` writes stall a little, more at
  higher rates.
- The FIFO counters above missed nearly all of it (`read full` 1.8 % at
  75 MHz while CLK stopped for a large part of every read): most likely
  the OCTOSPI stops CLK before the FIFO level reaches 32.
- **So every `u1` result in this README (2026-12-07 on) had long pauses in
  the reads and short ones in the writes**, not a continuous clock. They
  are still valid results, for that (much faster than `u0`) clock; the
  "continuous clock" conclusions drawn from them aren't.
- **With MDMA (`u2`/`u3`, `b2`): writes continuous up to 90 MHz, reads up
  to 75 MHz**; reads at 80-90 MHz pause about one CLK cycle per 16 bytes
  (the MDMA's latency per FIFO request). The end of a 258-byte write
  still stalls in ~30 % of the writes at 90 MHz. (Fixed for reads with
  32-byte requests, see the next section.)
- `u1` has the higher transfer rate (~61,700/s against ~54,000/s): its
  setup per data phase is cheaper; the rate says nothing about stalls.
- Details, and how MDMA got there (bursts, chained tail step, timing
  method): Nucleo_OSPI_DTR README, "u2: MDMA".
- Recalibrating and the long runs with `u2` were done the same day
  (`autocal.py --access`, `u2` by default since 2026-12-09): see "Third
  run: MDMA (`u2`), continuous clock".

#### MDMA reads with 32-byte requests (2026-12-09)

The sharp step between 75 MHz (no read stalls) and 80 MHz (one CLK cycle
per 16 bytes) pointed at a fixed cost per MDMA request rather than a
throughput limit. New firmware setting `x<n>`: the bytes the MDMA moves
per read request, `x32` (now the default) instead of 16. The request still
comes at the FIFO threshold (16 bytes present); when the MDMA reads `DR`
before the other 16 have arrived, the OCTOSPI holds that bus access until
they have (RM0468, `OCTOSPI_DR`), so the data stays correct. Same length
test (`u3`, 100,000 loop transfers each, read excess 254 minus 62 bytes):

| read stall per extra 192 bytes | 80 MHz | 90 MHz |
| ------------------------------ | ------ | ------ |
| `x16 b2` (before)              | +160   | +177   |
| `x32 b2` (default now)         | **0**  | **-34** |
| `x32 b3` (one 8-beat burst)    | +16    | +4     |

- **With `u2`/`u3` and `x32`, reads run with a continuous clock up to 90
  MHz**, like the writes. The -34 ns is within the fixed overhead's spread.
- So it was the per-request latency, not `DR` read throughput (the
  "~165 MB/s" estimate in the firmware README was wrong).
- `quicktest_u2.sh` (now sets `b2,x32` explicitly; the Nucleo keeps
  settings between runs) with the recommended (`u1`-calibrated) settings:
  0 bad in 1,000,000 loop transfers at each of 75/80/90 MHz, `read full`
  0, read excess avg 285/365/223 ns. So the recommended settings also hold
  with a continuous clock, at least for 1M loop transfers each.
- Left then: the end-of-write stall of 258-byte writes (`write empty`
  0.2 % / 0.015 % / 32 % at 75/80/90 MHz). Fixed the same day with `a2`
  (now the firmware default): the CPU writes the first n % 4 + 16 bytes,
  the MDMA the rest in 32-bit bursts, so there's no tail step; write
  excess ~300-320 ns flat over 75-90 MHz, 0 bad (Nucleo_OSPI_DTR README,
  "Write tail"). **So with `u2` both directions run with a continuous
  clock up to 90 MHz, also for 258-byte writes.**
- Recalibrated with `u2` and verified with long runs the same day: see
  "Third run: MDMA (`u2`), continuous clock".

#### 4096-byte transfers (2026-12-09)

The Nucleo takes `n<n>` up to 4096 now, `loop_test.py --length` too, at
first for the PRBS modes only (`--mode read` / `write`, `--calibrate`,
`--wcalibrate`, `--wauto`): this design checks PRBS writes of any length
up to 64 KB (16-bit count) and sends PRBS reads of any length, but the
loop buffer was 256 bytes then. Since the 4 KB loop buffer (later the same
day, see "Design" / "Buffers") `--mode loop` / `loopprbs`, `--auto`,
`--hcalibrate` and `autocal.py --length` take up to 4096 too.

**4 KB loop buffer on hardware (2026-12-09, `u3,b2,x32,a2`, recommended
settings, no recalibration):**

- `quicktest_u3.sh` (256-byte loop transfers, now through the block
  RAM): 0 bad, 1,000,000 each at 75 / 80 / 90 MHz, TIME and transfer
  rate as before.
- 4096-byte loop transfers, `--mode loop` and `loopprbs`, 100,000 each at
  80 MHz `y62` and 90 MHz `y60`: **0 bad** (raw: `loop4k.txt`). TIME
  excess flat (writes 300-450 ns, reads 280-620 ns): continuous CLK in
  both directions, ~156 MB/s per direction on the bus at 80 MHz, ~176 at
  90. ~10,000 round trips of 4 KB per second (`loop_test.py` shows 82 /
  87 MB/s, both directions counted).
- 10 MHz past 256 bytes on fewer lines (the even/odd bank alternation):
  `l4 q1` 600 bytes 10,000 clean; `l1 q0` 64 and 300 bytes 1,000 each
  clean.
- **`l1 q1` (1 line with DQS) fails every transfer, at 64 bytes too**, so
  not the new buffer: the two reads agree, and the bytes read only ever
  have bits 7, 6, 1, 0 set (cycles 2 and 3 of each byte read as 0). 1 line
  was only ever brought up with `q0` (2026-12-05), DQS on 8 lines; the
  simulation passes `l1` with DQS, so this is on the Nucleo side or the
  wiring of single-line DQS reads. `l4 q1` and `l8 q1` work.
  **Explained 2026-12-10: an STM32H72x erratum** (ES0491 2.8.8, "Single-,
  dual- and quad-SPI modes not functional with DQS input enabled", no fix,
  no workaround). PRBS read dumps at 10 MHz: byte k holds the bits of CLK
  cycle 4k+3 in bits 7..6 and of cycle 4k+4 in bits 1..0, bits 5..2 are 0,
  and every bit kept is correct, so the Au and the wiring are fine. Use DQS
  with `l8` only (`l4 q1` worked, but isn't supported by ST). Details, and
  the related 2.8.9 (extra bytes after short DQS reads, now flushed by the
  firmware), in the Nucleo_OSPI_DTR README, "DQS errata".

**Calibration with 4 KB transfers (2026-12-10, `autocal_20261210_150915/`):**
`./autocal.py --rates 80 --length 4096` with the transfer counts divided
by 16 (same bytes as the 256-byte runs: `--auto-xfers 125000
--wauto-xfers 62500 --pick-xfers 312500 --verify-loop 1250000
--verify-write 312500 --margin-xfers 62500`), `u3`, 37 minutes. **Pass,
and the same settings as with 256 bytes** (`autocal_20261209_182555/`, `u2`):

| 80 MHz | 256 bytes | 4096 bytes |
|--------|-----------|------------|
| reads: PRBS / clean in all / set | y35..y92 / y41..y83 / y62 | y36..y87 / y42..y85 / y63 |
| write taps | `j16,i0:1,i4:a,i17:4,i10:10,i7:a0,i21:40` | `j17,i0:1,i5:a,i18:4,i12:10,i8:20,i22:40,i7:80` |
| IO0 write window | s-22..s-9 | s-23..s-10 |
| verification + margins (y±2, j±2) | clean | clean |

Every line's write window moved by at most 1-3 steps, the same scatter as
between two runs at one length. So the length of a transfer doesn't
matter: the errors depend on the local data pattern, not on how long the
bus has been busy (no droop or heating over a 26 us data phase). The
256-byte settings are fine for 4 KB transfers. The harvest found 8 read
and 479 write transfers (`h80.txt`, `w80.txt` there, 4096 bytes each).

Sweep at the recommended 80 and 90 MHz settings, 100,000 PRBS reads and
writes each of 64, 256, 1024 and 4096 bytes, `u1` and `u2` (details and
the table in the Nucleo_OSPI_DTR README, "4096-byte transfers"; raw
output `sweep80.txt`, `sweep90.txt`):

- **0 bad in all 3.2 million transfers**, 1.6 GB of them in 4 KB
  transfers, also at 90 MHz `y60` (only `y59..y61` clean): long transfers
  need no extra margin.
- `u1` stalls CLK a lot on long reads (excess ≈ the ideal time at 4 KB)
  and some on writes.
- With MDMA the clock runs continuously over 4 KB: at 80 MHz with `u2`
  (153 / 155 MB/s read / write on the bus), at 90 MHz with `u3` (174 MB/s;
  `u2`'s SR polling cost ~2 % stalls there). `u3` is the default of
  `autocal.py` now; `quicktest_u3.sh` is the `u3` version of
  `quicktest_u2.sh`.
- The MB/s `loop_test.py` prints are the firmware's per-transfer CPU
  work (~130 us per 4 KB transfer: test data, compare, status), not the
  bus; the firmware's `STEPS:` line splits that up.

**4 KB loop check on the current wiring (2026-12-11)**, IO0, IO7 and IO5
twisted with GND, at the 256-byte settings of "Recommended settings per
CLK rate" (75/80 MHz from `autocal_20261211_131848/`, 90 MHz from
`autocal_20261210_225251/`):
`./loop_test.py -n 1000000 --length 4096 -i <settings>`, `u3`. 1,000,000
random loop transfers per rate (4.1 GB each way, as many bytes as
16,000,000 transfers of 256 bytes):

| CLK | result | TIME excess avg / max, write (ns) | read (ns) | data phase write / read | `loop_test.py` MB/s |
| --- | ------ | --------------------------------- | --------- | ----------------------- | ------------------- |
| 75 MHz | 0 bad | 289 / 1269 | 327 / 512 | 27.7 / 27.8 us | 79 |
| 80 MHz | 0 bad | 292 / 803 | 483 / 1618 | 26.0 / 26.3 us | 82 |
| 90 MHz | 0 bad | 447 / 1389 | 283 / 794 | 23.3 / 23.2 us | 87 |

- **The 256-byte settings hold for 4 KB transfers** on this wiring too; no
  separate 4096-byte calibration needed.
- **CLK runs continuously**: the excess is 1-2 % of the ideal data phase
  (22.9-27.5 us) and no larger than at 256 bytes (e.g. 685 ns average on
  the 80 MHz autocal writes), so it is a fixed cost per transfer, not
  stalls that grow with length. At 90 MHz the data phase runs at about
  176 MB/s (180 ideal).
- The printed MB/s is about half the bus rate because of the firmware's
  fixed work per transfer (~94-103 us in total): fill 11 us, write pre
  13 us, read post 8 us, check 6 us (`STEPS:` line).
- **Firmware with 64-bit copies / zeroing / compare (2026-12-13)**
  (Nucleo_OSPI_DTR README, "64-bit accesses"): 4 KB loop transfer at DTR
  90 MHz 94.0 -> 84.3 us (`loop_test.py` 87 -> 96.5 MB/s), SDR 140 MHz
  106.8 -> 99.6 us; write pre 9.3, read post 7.7, check 4.8, command etc.
  (with the loop read's zeroing) 7.8 -> 3.8 us. `test_everything.sh`
  passes all 14 steps,
  calibration maps as on 2026-12-12 (DTR 90 reads `y43..y71`, SDR 140
  `y77..y128`, writes `s0..s26`), so bus timing is unaffected. SDR writes
  (1 padding byte) got the shift-merge copy afterwards: SDR 140 4 KB loop
  write pre 11.8 -> 9.6 us, total 97.4 us (83.6 MB/s), 0 bad.

### Write calibration (2026-12-07)

First the data IDELAYs alone were made variable (opcode `0xD0`, `cw<n>`
sweeping taps 0..31 on all lines). Setup C, `l8 q1 k1 u1`, 256-byte PRBS
writes:

| CLK    | data tap sweep (1000 writes per tap, `#` = 10 or more bad) | long runs                                          |
| ------ | ---------------------------------------------------------- | -------------------------------------------------- |
| 70 MHz | tap 0: 7 bad, tap 1: 6, taps 2..31 `#`                     | tap 0: 6.1e-3 per write, tap 5: 8.4e-2 (14x worse) |
| 60 MHz | taps 0..15 clean, 16..23: 1,0,1,1,2,1,4,5, 24..31 `#`      | -                                                  |

- **Writes are a timing problem, and the Au samples too early.** Less data
  delay is better, and at 70 MHz even tap 0 isn't enough; at 60 MHz the
  clean run starts at tap 0, so its other edge is out of reach. Delaying
  the data can only move the sample point earlier.
- The errors are single bits, almost all 0 read as 1 (the previous
  transfer's 1), mostly in even bytes (the rising-edge transfer). At tap 0
  only IO0 and IO1 fail; at tap 5 also IO3, IO4, IO7. So IO0/IO1 arrive
  latest, or have the slowest falling edges.
- The timing model put the risk on the other side (CLK late, hold), so the
  Nucleo's outputs or the wires are later than DS13313 + 0.5 ns skew
  assume.

So CLK got an IDELAY as well (before BUFIO and BUFR): delaying it moves the
sample point later. `0xD0` with bit 24 sets it, and `cw<n>` now sweeps the
skew s = data tap - CLK tap from -31 to 31 (about -2.4..+2.4 ns; the
fixed parts of the two IDELAYs about cancel). Power-up `IN_DELAY` 12 / `CLK_DELAY` 0 is about the old tap 5; the old tap
0 is about s = 6..8 now. If one CLK tap helps all lines but IO0/IO1 still
lead the errors, the per-line data taps (`i<n>:<mask>`) can delay the other
lines to match.

With the CLK IDELAY, 70 MHz (`l8 q1 k1 y83 u1`, 1000 writes per s; the
read calibration was unchanged, `y46..y120`):

```
  s -31..  0  ####5.........................1.
  s   1.. 31  ..3.38#########################
```

Clean `s-26..s-2` (25 values, about 2 ns), set `s-14` = data tap 0, CLK
tap 14 (`i0,j14`): the sample point moved about 1.1 ns later than the
data-only IDELAY at tap 0 allowed. Both edges of the window are now in the
sweep: s <= -27 samples too late, s >= 6 too early (single errors already
at s-1, s3, s5). Where nothing was clean before, writes at 70 MHz now have
a window of about 2 ns.

Long run at `s-14` (`-i f70,l8,q1,k1,y83,u1,i0,j14`, `--mode write`):
**1,000,000 PRBS writes of 256 bytes, 0 bad** (< 3e-6 per transfer, 95%),
where the data-only IDELAY gave 7.5e-2 at tap 5 and 6.1e-3 at tap 0.

80 MHz, same setup, 1000 per step:

```
  y   1.. 32  ##############################9#
  y  33.. 64  #5947512151.1..2...1............
  y  65.. 96  ......................1.1..1..33
  y  97..128  6###############################
  s -31..  0  ##############5..............166
  s   1.. 31  ###############################
```

Writes: clean `s-16..s-3` (14 values, about 1.1 ns), set `s-9` (`i0,j9`).
The window is 11 steps narrower than at 70 MHz, about the 0.9 ns shorter
transfer; the late edge moved in by 10 steps, the early edge by about 1.
Reads: clean `y53..y86`, set `y69`, with single errors on both sides (the
earlier 10,000-per-y calibration at 80 MHz gave `y65..y90`).

Long write runs at 80 MHz (`--mode write`, 1,000,000 x 256 bytes):

| settings (`-i ...`) | IO0 at | IO1..IO7 at | bad writes                                                        |
| ------------------- | ------ | ----------- | ----------------------------------------------------------------- |
| `i0,j9`             | s-9    | s-9         | 39 in 264,468 (1.5e-4), stopped: all IO0, 0 read as 1, even bytes |
| `i0,j12,i3:fe`      | s-12   | s-9         | 1 (IO0, 0 read as 1)                                              |
| `i0,j15,i6:fe`      | s-15   | s-9         | **0**                                                             |

IO0 arrives later than the other lines: its window ends a few steps before
the common one, so it needs its own, later sample point. `j` moves all
lines later, `i<n>:fe` gives IO1..IO7 the same taps back, so only IO0
moves. With IO0 6 steps later, **80 MHz writes with a continuously running
CLK are clean** (correction 2026-12-09: `u1` does not keep CLK running, see "Correction: `u1` stalls CLK too") (< 3e-6 per transfer, 95%), where without the CLK IDELAY
about 1 in 4 failed. `cw<n>` swept all lines together then; it now
counts errors per line and sets the per-line taps itself (see
`--wcalibrate` under "Scripts").

Reads with these taps (`--calibrate 10000`): clean `y65..y86`, set `y75`
(the same window as before the CLK IDELAY: DQS moves with the data), then
1,000,000 PRBS reads clean. Both directions, loop mode (write, read back,
compare): **`-i f80,l8,q1,k1,y75,u1,i0,j15,i6:fe`, 1,000,000 x 256 bytes
each way, 0 bad**. So with the write sampling calibrated (CLK IDELAY, IO0
deskewed), 80 MHz octal DTR holds in both directions with `u1` (meant as
a continuously running CLK; it isn't, see "Correction: `u1` stalls CLK
too").

IO0's window at 80 MHz (`--mode write`, IO1..IO7 at s-9, IO0 moved with
`j<9+d>,i<d>:fe`):

| IO0 later by | IO0 at | bad writes         | errors                                           |
| ------------ | ------ | ------------------ | ------------------------------------------------ |
| 0            | s-9    | 1.5e-4             | even bytes, 0 read as 1 (too early)              |
| 3            | s-12   | 1 in 1,000,000     | even byte, 0 read as 1                           |
| 6            | s-15   | **0 in 1,000,000** |                                                  |
| 9            | s-18   | 8 in 1,000,000     | odd bytes, 0 read as 1 (too late)                |
| 12           | s-21   | 101 in 4,834       | odd bytes                                        |
| 15           | s-24   | 101 in 145         | odd bytes, up to 5 per transfer, both polarities |

- At the 1e-6 level IO0 is clean over only about 4..8 steps (~0.4 ns);
  6 is the middle, with ~0.2 ns margin each side. The 1000-per-step sweep
  showed 14 clean steps for all lines: it can't see 1e-5 errors. For
  margin, 70 MHz (a ~0.9 ns wider window) is the safe rate.
- The early edge fails in even bytes (the transfer sampled at the rising
  CLK edge), the late edge in odd bytes (sampled at the falling edge). So
  the rising- and falling-edge transfers have offset windows, and only
  their overlap is usable: what a CLK with a longer high than low phase at
  the Au (or asymmetric CLK edges) would do. The IDDR samples both edges
  of the same clock, so no delay can correct that; a scope on CLK at the
  Au pin (high vs low time at 80 MHz) would show it.

#### CLK twisted with a GND wire (2026-12-07)

CLK got its own GND wire, twisted with it (the last free GND pin on the
Br). 80 MHz, `l8 q1 k1 u1`, now 10,000 per step:

```
  y  33.. 64  ##################788662511.2..2
  y  65.. 96  ..........................11244#
  s -31..  0  #############......2116598######
  s   1.. 31  ###############################
```

- Reads: clean `y65..y90` (was `y65..y86`), set `y77`: the late edge
  moved out by 4 steps.
- Writes: clean `s-18..s-13`, set `s-15`, all lines (`i0,j15`).
  **1,000,000 PRBS writes clean without a separate IO0 tap**, where before
  the twist all lines together failed (1.5e-4 at s-9, all IO0) and only
  IO0 6 steps later than the others was clean. The window moved about 2
  steps later and one CLK tap now fits all 8 lines.
- Both directions (loop mode), **`-i f80,l8,q1,k1,y77,u1,i0,j15`:
  1,000,000 x 256 bytes each way, 0 bad**. This is the 80 MHz setting
  now: no per-line taps.
- Margin (`--mode write`, all lines moved with `j`): `j12` (s-12) 47 bad
  in 1,000,000, all IO0, even bytes, 0 read as 1 (too early); `j18`
  (s-18) 30 bad, IO5 (28) and IO4 (2), odd bytes, 0 read as 1 (too late).
  So s-15 has about 2 steps (~0.15..0.2 ns) each side, about what IO0
  alone had before the twist: the twist moved the window, it didn't widen
  it much. IO0 is still the latest line, IO4/IO5 now the earliest.
- Per-line deskew for margin: IO0 2 steps later, IO4/IO5 2 steps earlier
  than the rest: **`i0,j17,i2:fe,i4:30`** (IO0 at s-17, IO1..IO3, IO6,
  IO7 at s-15, IO4/IO5 at s-13). 1,000,000 PRBS writes clean, and also
  with all lines moved 3 steps either way (`j14`, `j20`, same `i` taps),
  where without the deskew 3 steps failed on both sides (4.7e-5 / 3e-5).
  So the deskew gives at least 3 steps (~0.23 ns) each side. This is the
  recommended 80 MHz write setting. Both directions (loop mode) with it,
  **`-i f80,l8,q1,k1,y77,u1,i0,j17,i2:fe,i4:30`: 1,000,000 x 256 bytes
  each way, 0 bad**. Longer runs later showed `y77` is too early for
  reads (see "Long runs at 80 MHz" below): use `y81`.

#### Automatic per-line calibration (2026-12-07)

`cw` now counts bad writes per IO line. 80 MHz, `l8 q1 k1 u1`, 10,000
writes per s (reads: clean `y65..y88`, set `y76`):

```
  s      -31                            0                             31
  any    #############......21.55877####################################
  IO0    #########3.........21.55777####################################
  IO1    ##########..............1218###################################
  IO2    ####........................................................2##
  IO3    ########51......................257#########################9##
  IO4    ############4...................1159###########################
  IO5    #############.....................244##########################
  IO6    #######6.......................................................
  IO7    #########..........................37##################9#######
```

| line | clean s    | values | middle |
| ---- | ---------- | ------ | ------ |
| IO0  | s-21..s-13 | 9      | s-17   |
| IO1  | s-21..s-8  | 14     | s-15   |
| IO2  | s-27..s28  | 56     | s0     |
| IO3  | s-21..s0   | 22     | s-11   |
| IO4  | s-18..s0   | 19     | s-9    |
| IO5  | s-18..s2   | 21     | s-8    |
| IO6  | s-23..s31  | 55+    | s4+    |
| IO7  | s-22..s3   | 26     | s-10   |

Set: CLK tap 17, data taps 0 2 17 6 8 9 21 7
(`-i j17,i0:1,i2:2,i17:4,i6:8,i8:10,i9:20,i21:40,i7:80`).

- The lines differ far more than the hand deskew assumed: IO0's window is
  9 steps (~0.7 ns), IO1's 14, IO2's and IO6's over 55 (4.3 ns of the
  6.25 ns transfer). So the wiring, not the Au or the Nucleo, sets the
  limit, and IO0/IO1 are the lines to rewire first.
- It agrees with the hand results: IO0 s-17 (by hand s-17), IO1 s-15, and
  IO5's late edge at s-18 (30 errors in 1,000,000 at s-18 by hand). IO4
  and IO5 have more room on the early side than assumed: middles s-9/s-8,
  not s-13.
- The margin is now set by IO0 alone: about 4 steps (~0.3 ns) each side.
- Checked with 1,000,000 PRBS writes each: the calibrated taps (`j17`)
  clean; all lines 4 steps earlier (`j13`) 3 bad, 4 steps later (`j21`)
  3 bad, all IO0 (even bytes too early, odd bytes too late). So IO0 sits
  in the middle of its window, with errors starting at the 3e-6 level 4
  steps either side, and no other line fails there.
- Both directions (loop mode) with the calibrated taps and `y76`:
  **1,000,000 x 256 bytes each way, 0 bad**. So the full calibration
  (`--calibrate 10000 --wcalibrate 10000`) finds a working 80 MHz setup
  on its own, with more margin than the hand-tuned one.

#### 85 and 90 MHz (2026-12-07)

The same calibration (`--calibrate 10000 --wcalibrate 10000`), same wiring:

| CLK    | reads: clean `y`                                                     | writes: IO0 / IO1 window | other lines | all lines together |
| ------ | -------------------------------------------------------------------- | ------------------------ | ----------- | ------------------ |
| 80 MHz | `y65..y88` (24)                                                      | 9 / 14 steps             | 19..56      | 6 steps            |
| 85 MHz | `y64..y70` (7), errors ~1e-4 on both sides and a single one at `y71` | 6 / 8 steps              | 14..52      | 2 steps            |
| 90 MHz | `y66` only, ~1e-4..1e-3 around it                                    | 3 / 5 steps              | 8..47       | none               |

- Writes shrink as expected (about 9 steps per 0.69 ns shorter
  transfer), and the per-line deskew still finds a setting at 90 MHz, but
  with IO0 only 1 step from either edge.
- **Reads become the limit above 80 MHz.** The DQS window falls from 24
  `y` values to 7 and then 1, and the errors around it are spread out at
  1e-4 rather than a sharp edge. Reads can't be deskewed per line: the
  Nucleo's delay block only delays DQS for all lines, and the Au (Artix-7,
  HR banks only) has no ODELAY to pre-skew its outputs.
- So **80 MHz is the limit of this wiring** in both directions; 85 MHz
  might work at around 1e-5 errors per transfer, 90 MHz not.

#### Would a proper board need the per-line taps?

Probably not; one calibrated CLK tap for all lines should do.

- The skew corrected here, IO0 about 4 taps (~0.3 ns) later than IO4/IO5,
  is about 6 cm of wire at ~5 ns/m: easily the jumper wires (different
  lengths and routes), the stacked headers and the Nucleo's own traces to
  its Zio/Morpho connectors, which ST didn't length-match for OCTOSPI.
  Wires also give each line a different ground return and crosstalk, so
  its edge timing depends on the data (IO3's ground bounce, and twisting
  CLK with GND moving the window, both showed that).
- On a board with traces matched to a few mm (20..30 ps, well under a
  78 ps tap) over a ground plane, every line has a short, equal return
  path: far less ringing, ground bounce and crosstalk. The parts add
  little: the Au's outputs differ by 0.03 ns (timing report), its inputs
  are in one bank with identical paths, and the H723's pin-to-pin skew is
  typically on the order of 100 ps (not specified separately). What's
  left is maybe 1..2 taps, in a window much wider than on wires.
- Still needed: one write calibration (`cw`, all lines together) and the
  read calibration (`y`). The timing model put the write window in the
  wrong place (the Au sampled too early), and a board shifts the absolute
  timing again; calibrating at startup is cheap and covers board,
  temperature and part variation.
- Per-bit deskew is standard at much higher rates (e.g. FPGA DDR memory
  interfaces), where a tap is a large part of the bit time. At 160 Mb/s
  per line with a matched layout it normally isn't needed. Keeping
  `i<n>:<mask>` costs nothing, and it makes a quick board check: a wide
  `cw` window with all lines together means the layout is fine.

#### Long runs at 80 MHz: the real read window (2026-12-07)

With the hand deskew (`-i f80,l8,q1,k1,y77,u1,i0,j17,i2:fe,i4:30`),
runs of 5 and 20 million transfers found three problems that 1,000,000
didn't. All are fixed or avoided now:

- **PRBS address overflow (firmware).** `--mode read` and `--mode write`
  both failed at seed 1 transfer 1109269 with `XFER: HAL error 0x1` (a
  100 ms timeout). That transfer's seed is `0xFFFFFFCA`. It goes out as
  the address, and address + 256 bytes passes 4 GB (`DeviceSize = 32`),
  so the OCTOSPI raises TEF and never ends the data phase. The firmware
  now clears the top bit of seeds in the top 1 KB. `XFER` errors now
  also say which step timed out and show the OCTOSPI's `SR`.
- **IO0 → IO1 crosstalk on reads.** Loop mode failed at transfer 4366010
  (seed 1) in every run: byte 171 `01` read as `03`, IO1. The bytes
  around it are `FC 01 DB`: IO0 rises while IO1 stays low and six lines
  fall, then nearly everything switches back. Loop mode called it
  `WRITE`, but it is a read error that repeats with the same data (one
  `READ` among 100 `WRITE`s, and moving IO1's write tap changed
  nothing). Replaying that transfer (`--only 4366010`): `y77` fails
  every time, `y78` about 1 in 3, **`y79` and up clean**. A sharp early
  edge for this one pattern, about once in 4 million random transfers.
- **Stale preamble (Au).** At `y83`, byte 0 `FD` sometimes read as
  `FF` (IO1, 4 in 5.7 million), but replaying those transfers never
  failed. All four followed a read that ended with IO1 = 1, 0: the
  preamble cycle sent the last two bytes of the previous read (`rd_b0`
  / `rd_b1` are only loaded at that edge). It now sends `FF`.
  `y83` afterwards: 6,000,000 clean.

Late side, random data, after the preamble fix (2,000,000 each, or until
100 bad):

| `y` | bad / transfers | rate   |
| --- | --------------- | ------ |
| 83  | 0 / 6,000,000   | -      |
| 86  | 9 / 2,000,000   | 4.5e-6 |
| 88  | 30 / 2,000,000  | 1.5e-5 |
| 90  | 100 / 1,325,101 | 7.5e-5 |
| 92  | 100 / 388,341   | 2.6e-4 |

- **The read window is `y79..y83`** (5 steps): a sharp early edge set
  by the crosstalk pattern, a soft late edge (about 3x more errors per
  2 steps from `y86`).
- **`-i f80,l8,q1,k1,y81,u1,i0,j17,i2:fe,i4:30`: 20,000,000 loop
  transfers, 0 bad** (5.12 GB each way, seed 1, which contains all the
  transfers that failed above). This is the 80 MHz setting with a
  continuously running clock (correction 2026-12-09: `u1` does not keep CLK running, see "Correction: `u1` stalls CLK too").
- The PRBS read calibration (`--calibrate 10000`: `y65..y88`, set
  `y76`/`y77`) misses both edges. Random data hits the bad patterns
  only about once in a million transfers, so 10,000 reads per `y` never
  see them. The earlier 1,000,000-transfer runs at `y75`..`y77` were
  clean for the same reason. Crafted patterns don't find them either
  (see "Pattern calibration" below); long runs do.
- `loop_test.py --only T` (firmware `o<n>`) repeats transfer T on every
  iteration. A pattern that fails once in millions then fails, or not,
  on every try, so a `y` or tap change shows its effect in a second.

#### Pattern calibration (2026-12-07)

Can crafted data find the real read window with 10,000 reads per `y`,
without runs of millions? Not on this wiring. 80 MHz, `-i
f80,l8,q1,k1,y81,u1,i0,j17,i2:fe,i4:30`:

| calibration                               | clean       | lines at the edges                  |
| ----------------------------------------- | ----------- | ----------------------------------- |
| real window (long runs, above)            | `y79..y83`  | IO1 early                           |
| `--calibrate 10000` (PRBS)                | `y64..y88`  | -                                   |
| `--pcalibrate 10000` (12 crafted buffers) | `y61..y101` | IO1/IO0/IO5 early, IO0/IO5/IO7 late |

The crafted and generic buffers are **milder than random data** on both
sides. Their `FC 01 FF` chunk (IO1 low, IO0 rising, six lines falling)
looks like the real `FC 01 DB`, yet it doesn't fail.

Which part of the real data the failure needs (`--pcalibrate 2000
--pcontext ...`, real bytes around byte 171 in random surroundings):

| context        | real bytes                     | early edge |
| -------------- | ------------------------------ | ---------- |
| whole transfer | 0..255                         | `y79`      |
| ±64, ±16, ±8   |                                | `y80`      |
| ±4             | `C7 50 81 FC [01] DB FE 0F AB` | `y79`      |
| 4 before       | `C7 50 81 FC [01]`             | `y79`      |
| **3 before**   | **`50 81 FC [01]`**            | **`y81`**  |
| 4 after        | `[01] DB FE 0F AB`             | `y26`      |
| ±2             | `81 FC [01] DB FE`             | `y25`      |
| ±1             | `FC [01] DB`                   | `y25`      |
| 0              | `[01]`                         | `y60`      |

- Only the bytes before matter, and three are enough: `50 81 FC 01`.
- With byte 168 random (±2) it never fails, even though all four random
  bytes had IO1 = 0 there too, so IO1's own low run isn't the trigger.
  One of them was `54`, which differs from the real `50` only in IO2.

Bit-level knockout (`--pcontext 3:0:K:M`, 2000 reads per `y`): each line
of bytes 168..170 flipped in turn. "Needed" = flipping it removes the
failure (window starts at `y25`/`y26` instead of about `y80`):

| byte | value | needed                                             | don't matter                        |
| ---- | ----- | -------------------------------------------------- | ----------------------------------- |
| 168  | `50`  | IO0, IO3, IO4, IO6; IO2 partly (fails up to `y52`) | IO1, IO5, IO7                       |
| 169  | `81`  | IO1..IO6                                           | IO7; IO0 hardly (fails up to `y73`) |
| 170  | `FC`  | all 8                                              | -                                   |

- **No single aggressor:** about 18 specific bits over the three
  transfers before byte 171 (plus those of 171 itself, not tested). Any
  change to the large `FC` -> `01` switch removes the failure.
- **Which wires switch matters, not only how many.** Flipping IO1, IO2,
  IO3 or IO5 in byte 168 gives the same number of rising and falling
  lines at every transition, yet IO1 and IO5 still fail, IO3 is clean
  and IO2 partly.
- **The memory is about 3 transfers (~19 ns at 6.25 ns per transfer).**
  Crosstalk between neighbouring wires would act at once; this looks
  more like ringing in the shared ground/return path, set off by a
  particular switching sequence.
- **That also explains the rarity:** with roughly 25 required bits, random
  data matches at a given byte about once in 2^25. Over ~250 positions per
  transfer that's about once per 100,000..300,000 transfers. Observed:
  once in about 4 million, the same rough range given the partly needed
  bits and the byte parity.

**Conclusion:** the failure depends on the exact switching of most lines
over 3 transfers (which wires run together, their returns). That is
specific to this wiring. A generic set can't cover all such histories:
for 7 aggressors over 4 transfers that's about 2^28 cases, of which only a
few are bad on a given board. Random data hits this one about once in 4
million transfers. Practical options are long runs (as done for `y81`),
or **harvesting**: run random transfers at a `y` just outside the PRBS
window, where the rare patterns fail far more often, keep the transfers
that fail, and calibrate by replaying them. That adapts to any board
without knowing the physics (`loop_test.py --save` keeps the failing
transfers, `--hcalibrate --harvest` replays them with the Nucleo's
`h<seed>:<i>` / `ch<n>`; `--auto` runs the whole sequence, see the
script's docstring; results below). On a board with matched
traces over a ground plane, couplings like this should be much weaker,
and PRBS calibration may well be enough.

#### Harvesting at 80 MHz (2026-12-08)

Settings `-i f80,l8,q1,k1,y..,u1,i0,j17,i2:fe,i4:30`. Clean `y` per set of
transfers (2000 reads of each transfer per `y` unless noted):

| set                                                            | transfers | early edge (last bad `y`)       | late edge (first bad `y`) | clean          |
| -------------------------------------------------------------- | --------- | ------------------------------- | ------------------------- | -------------- |
| PRBS reads (5000 per `y`)                                      | -         | `y58..y62` (sparse)             | `y90`                     | `y59..y89`     |
| seed 1 transfer 4366010 (`h_known.txt`)                        | 1         | `y78..y81`, varies between runs | `y105`                    | `y82..y104`    |
| manual harvest at `y62` (29) and `y93` (128) (`h80.txt`)       | 157       | `y73` (IO1)                     | `y85..y86` (IO1)          | `y78..y85`     |
| `--auto`, harvest at `y58` (100) and `y90` (77) (`h_auto.txt`) | 177       | `y78` (IO1)                     | `y84` (IO1, IO4)          | `y79..y83`     |
| **all three together**                                         | 335       | `y77` (IO1)                     | `y83` (IO1, 2 in 670,000) | **`y78..y82`** |

- **Harvesting is fast.** Just outside the PRBS window one random
  transfer in about 15,000-35,000 fails at the early edge (`y58`, `y62`)
  and one in 2,300-17,000 at the late edge (`y90`, `y93`). At a good `y`
  the same failures take millions of transfers to show up.
- **The early edge fails in odd bytes, the late edge in even bytes**, one
  bit each. Early: mostly IO1 reading a 1 where a 0 was sent, the crosstalk
  class above (one failed at byte 171 with `03` for `01`). Late: a lone
  0 in a high byte read as 1 (`FF` for `FD`, `EF`, `DF`): IO1, then IO4,
  IO5, a few IO3.
- **Most errors were labelled WRITE** (both reads the same wrong data),
  but every such transfer reads clean at some `y` in the replay, so they
  were all read errors that repeat with the same data.
- **No drift:** `h80.txt` gave the same window in the morning and the
  afternoon (`y79..y84` and `y78..y85`). The windows differ because each
  harvest finds other transfers, and a larger one finds worse ones.
  Only transfer 4366010 moves by itself (`y81` 1 in 2000 one time, clean
  from `y79` another).
- **`--auto` converged in 2 rounds:** harvesting at the edges of its
  first replay window (`y77`, `y83`) found nothing in 2,000,000 transfers
  each.
- **All 335 transfers together** (the Nucleo holds up to 512) leave
  `y78..y82` clean, so the real read window at 80 MHz with a continuous
  clock (correction 2026-12-09: `u1` does not keep CLK running, see "Correction: `u1` stalls CLK too") is about 5 `y` wide, not the 31 values PRBS reads suggest. Its
  middle is `y80`. `y83` passed 20,000,000 random transfers, yet 2 of the
  harvested transfers fail there: random data alone can't place the edges.

#### Harvest files

A harvest file lists failing transfers, one per line. It doesn't hold the
data: the Nucleo regenerates each transfer from its seed and index
(`h<seed>:<i>`), so a file is small and only means something together
with `Nucleo_OSPI_DTR`'s random generator.

```
# 2026-12-08 14:17:41 --auto --length 256 -i f80,l8,q1,k1,y83,u1,...
loop 1796735861 256 8682 WRITE y58
```

The fields are source (`loop` = random loop transfers, `prbs` = PRBS
reads), seed, length, transfer index, error class and the `y` it failed
at. Only the first four are used; the class and `y` are notes. `#`
starts a comment (each run writes a header line with its date and `-i`).

**Written** only by `--save FILE`, always appending (with
`--auto` and no `--save`: a new `harvest_<date>_<time>.txt`). Writing
never reads the file, so running twice into one file can give duplicate
lines, which are harmless (dropped on loading).

**Read** only by `--harvest FILE` (repeatable), with `--hcalibrate` or
`--auto`. **Nothing is picked up automatically:** `--auto` without
`--harvest` starts from nothing (PRBS sweep, then its own harvest), even
if harvest files are lying around, and it doesn't replay what is already
in its own `--save` file either. To use old files, name them:

```
./loop_test.py --auto --harvest h_known.txt --harvest h80.txt --harvest h_auto.txt \
    --cal-only -i f80,l8,q1,k1,y80,u1,i0,j17,i2:fe,i4:30
```

On loading, duplicates are dropped, all transfers must have the same
length (`--length` is taken from them) and only the first 512 are used
(the Nucleo's `HARV_MAX`). With `--auto`, the transfers from `--harvest`
take places in those 512; new ones only fill what is left (at most 100
per edge and round). With the three files here (335) that leaves 177.

**When to use them:** a file is only valid for the wiring, CLK rate,
length and write taps (`j`, `i`) it was harvested with; which transfers
fail depends on all of these. On the same setup, replaying them is much
faster than harvesting again and adds transfers a new harvest may miss
(`--auto` alone gave `y79..y83`, all files together `y78..y82`). After a
change to any of these, don't use them: they would most likely replay
clean and say nothing about the new edges. Start a new harvest with
`--auto --save` instead.

The files in this directory (80 MHz, setup C with the CLK twist,
`j17,i2:fe,i4:30`, 256 bytes):

| file          | transfers | origin                                                                                                                         |
| ------------- | --------- | ------------------------------------------------------------------------------------------------------------------------------ |
| `h_known.txt` | 1         | seed 1 transfer 4366010, the IO1 crosstalk transfer found by hand; rare enough that a new harvest is unlikely to find it again |
| `h80.txt`     | 157       | `--save` runs at `y62` and `y93`                                                                                               |
| `h_auto.txt`  | 177       | `--auto --save h_auto.txt`, harvested at `y58` and `y90`                                                                       |

They are the data behind the table above and are needed to reproduce it;
`--auto` itself doesn't need them.

### Automatic write calibration (`--wauto`, 2026-12-08)

The write counterpart of `--auto`. `--wcalibrate` finds each line's write
window with PRBS writes only, so its edges may be as optimistic as the
PRBS read edges were (`y59..y89` against `y78..y82` harvested).
`./loop_test.py --wauto --cal-only -i f80,l8,q1,k1,y80,u1`:

1. **PRBS window per line**: `cw<n>` with `--wcalibrate N` writes per `s`
   (default 10,000), as before.
2. **Harvest at the edges**: PRBS writes (`m2`, the Au checks them, so a
   failure is a real write error, unlike the loop test's `WRITE` class)
   with **every line just outside its own window at once**: the early
   edge puts each line at `s` = its last clean `s` + 1, the late edge at
   its first clean `s` - 1 (taps as `cw<n>` sets them: CLK = minus the
   smallest `s`, data tap = `s` + CLK). Up to 100 failing writes per edge
   (`--wauto-xfers` writes at most, default 1,000,000); in round 1 an edge
   that finds nothing moves up to 3 steps further out. Only `WRITE`
   errors are kept (`SEED`, `STATUS` are not).
3. **Replay** (`cwh<n>`, 50 writes of each harvested transfer per `s`):
   the same sweep as `cw<n>` with the harvested data, new windows per
   line; their edges are harvested next, until a round finds nothing new
   (at most 4 rounds/usage
   ).
4. **Final replays**: `--auto-repeats` (default 3) with `--wauto-writes`
   (default 200) writes of each transfer per `s`. Each line gets the
   middle of its longest run of `s` clean in the PRBS sweep and in every
   final replay; the taps are set and printed as `-i` values.

Then recalibrate `y` (`j` moves the read window): `--wauto --auto` does
both in that order, and `--auto` prints the full `-i` line with the new
taps and `y`. Like `--wcalibrate`, it reads the Au's status after every
write, so the `y` in `-i` must already work for reads.

Write harvest files work like the read ones ("Harvest files"), but with
their own options so the two can't mix: new transfers go to `--wsave
FILE` (default `wharvest_<date>_<time>.txt`), old ones are replayed only
when named with `--wharvest FILE`. Each line is a `prbs` transfer (seed
and index of an `m2` run); the note after `WRITE` is the `-i` taps it
failed at. Loop transfers can't be used: the Au can only check PRBS data.

#### First run at 80 MHz (2026-12-08)

`./loop_test.py --wauto --cal-only -i f80,l8,q1,k1,y80,u1` (setup C with
the CLK twist), 501 transfers harvested
(`wharvest_20261208_194046.txt`). Clean windows of `s` per line:

| line | PRBS (10,000 per `s`) | clean in all 3 final replays | middle | was (`j17,i2:fe,i4:30`) |
| ---- | --------------------- | ---------------------------- | ------ | ----------------------- |
| IO0  | `s-21..s-13`          | `s-20..s-16` (5)             | `s-18` | `s-17`                  |
| IO1  | `s-20..s-8`           | `s-19..s-12` (8)             | `s-16` | `s-15`                  |
| IO2  | `s-27..s28`           | `s-26..s27` (54)             | `s0`   | `s-15`                  |
| IO3  | `s-22..s-2`           | `s-20..s-6` (15)             | `s-13` | `s-15`                  |
| IO4  | `s-18..s1`            | `s-16..s-2` (15)             | `s-9`  | `s-13`                  |
| IO5  | `s-17..s1`            | `s-16..s-3` (14)             | `s-10` | `s-13`                  |
| IO6  | `s-23..s31`           | `s-21..s31` (53)             | `s5`   | `s-15`                  |
| IO7  | `s-22..s1`            | `s-19..s-3` (17)             | `s-11` | `s-15`                  |

Result: **`j18,i0:1,i2:2,i18:4,i5:8,i9:10,i8:20,i23:40,i7:80`** (CLK tap
18, data taps 0 2 18 5 9 8 23 7).

- **Harvesting narrows the write windows as it did the reads**, mostly
  on the early side (larger `s`): by 3-4 steps on IO0, IO1, IO3, IO4,
  IO5, IO7. IO0 stays the narrowest line, 5 values. The old setting
  was still clean for all harvested transfers, but IO0 sat 1 step from
  its early edge (now 2 on both sides).
- **It didn't converge**: every round found new failures at the edges
  (round 4: 1 in 36,600 writes early, 1 in 1,570 late), so it stopped
  after 4 rounds with the list nearly full. The windows stayed the same
  from round 2 on, so the extra transfers changed nothing. Unlike the
  reads (nothing new in 2,000,000 transfers at `y77`/`y83`), the write
  edges are soft.
- **About 1 step of drift**: the third final replay had most windows 1
  step higher than the first two, the reason the result takes what is
  clean in all.
- Status reads at the late edge (CLK tap 28) worked: all errors kept
  there were `WRITE`. Harvest speed was 13,000-93,000 writes/s (lower at
  the late edge, where most writes fail).

#### Reads with the new taps (2026-12-08)

`--auto --save h80_j18.txt` with the `--wauto` taps: PRBS window
`y63..y86`, then 184 harvested transfers and **no `y` clean for all of
them**. IO1 is clean only at `y79..y80` (`y77..y81` before the 2
transfers harvested at `y76`); one or more transfers make IO4 fail at
exactly `y79..y81`, clean on both sides (`y78`, `y82..y97`): not an
early or late edge, more like ringing or crosstalk hitting the middle of
the bit for one data pattern.

- **The taps are not the cause**: the same 184 transfers replayed with the
  old taps (`j17,i2:fe,i4:30`, `--hcalibrate 1000`) give the same map
  (IO1 bad `y30..y78`, `y81..y96`; IO4 bad `y79..y81`). This harvest just
  found worse transfers than the 335 before, which had left `y78..y82`
  clean. `j17` -> `j18` moves the read window by less than one `y` here.
- **Random data is far milder**: harvesting found 0 bad in 2,000,000 at
  `y79` and 2 in 2,000,000 at `y76`.
- **The harvest counts rank `y` badly**: `--auto`'s fallback (fewest bad
  reads in the replays) would pick `y79`, which had **2 errors in
  20,000,000** loop transfers, both IO1 at an odd byte (`81` read as
  `83`: IO1's early edge; one labelled `WRITE`, the same signature, so a
  repeated read error). **`y80`: 0 in 20,000,000.** A rare transfer
  counts as much as a common edge failure in the replays, but not in
  random data; `autocal.py` therefore lets random runs decide between the
  best candidates.

### Everything in one run: `autocal.py` (2026-12-08)

`./autocal.py --rates 70,75,80` runs the steps below on its own and ends
with a verdict per rate: 1000 loop transfers at 10 MHz first, then per
rate (lowest first) a PRBS read window from `y = 10500 / f - 54`,
`--wauto` (write taps), `--auto` (read `y`), the two again if `y` moved
more than 6, then verification: 20,000,000 random loop transfers and
5,000,000 PRBS writes, which must both be clean for the rate to pass, and
margin runs at `y` ±2 and `j` ±2 (1,000,000 each, only reported). If no
`y` is clean for every harvested read transfer, the 3 best candidates each
get 5,000,000 random loop transfers and the fewest errors wins: the
harvest counts weigh a rare transfer like a common one (at 80 MHz the
fallback's `y79` had 2 errors in 20,000,000, both at IO1's early edge).
If candidates tie (usually 0 errors each), the `y` just outside them on
both sides get a random run too, and the tied candidate farthest from the
worse side wins.
Rates go up until one fails (`--keep-going` tries all); the result is
the highest that passed, and the Nucleo and Au are left at it. Output in
`autocal_<date>_<time>/`: `autocal.log` (everything), `report.md` (table
and final `-i` line), `results.json`, and per rate the harvest files
`h<f>.txt` (reads) and `w<f>.txt` (writes). About 20 minutes per
rate. All counts are options (`--help`); `--taps` sets the Au's taps to
start from.

`--access` picks the FIFO access for every step: `u3` (default since
2026-12-09, after the third run) = MDMA with `b2,x32,a2` and the CPU off
the bus during the data phase, set explicitly because the Nucleo
keeps its settings between runs, so the clock runs continuously in both
directions up to 90 MHz; `u2` = the same with SR polling for the FIFO
counters (the third run; ~2 % CLK stalls at 90 MHz on 4 KB transfers); `u1` = 32-bit CPU access as in the 2026-12-08
runs below (CLK stalls on longer transfers, see "Correction: `u1` stalls
CLK too"). The calibration commands (`c`, `cw`, `ch`, `cwh`) use the same
access as the loop runs; data phases under 32 bytes (status reads) are
CPU accesses either way.

Every bad transfer in the random runs (candidate picks, verification,
margins; the first 100 per run) is listed in `report.md` and
`results.json` with the ERR line and a command that replays it, e.g.
`./loop_test.py -i <settings of that run> --seed <s> --only <t> -n 100000 --dump`.
It is also appended to `h<f>.txt` (loop errors) or `w<f>.txt` (PRBS
write errors), tagged with the run, so a later `--auto --harvest h<f>.txt`
(or `--wauto --wharvest w<f>.txt`) calibrates with it.

`--harvest FILE` (more than once if needed) gives `--auto` known bad read
transfers to replay at every rate, e.g. `h_known.txt` or an earlier run's
`h<f>.txt`: `./autocal.py --rates 75,80 --harvest h_known.txt`. Random
harvesting finds a transfer like 16754160 (below) only by luck, about
once in 20,000,000.

#### First run: 75 and 80 MHz (2026-12-08)

`./autocal.py --rates 75,80`, 43 minutes in all (21.6 and 21.0 per rate),
`autocal_20261208_201758/`:

| CLK    | reads: PRBS / clean in all harvested / set | write taps (`--wauto`)                       | verification (loop / writes)       | margins (1M each)        |
| ------ | ------------------------------------------- | -------------------------------------------- | ---------------------------------- | ------------------------ |
| 75 MHz | `y58..y98` / `y73..y90` / `y81`             | `j18,i0:1,i2:2,i18:4,i4:8,i7:30,i20:40,i5:80` | 0 / 20M, 0 / 5M: **pass**          | `y79 y83 j16 j20` clean  |
| 80 MHz | `y64..y86` / none / `y80`                   | `j18,i0:1,i3:2,i19:4,i5:8,i8:30,i22:40,i6:80` | **1 / 20M**, 0 / 5M: fail          | `y78 y82 j16 j20` clean  |

- **75 MHz has room**: 18 `y` values clean for all 149 harvested
  transfers, and IO0, the narrowest write line, has 13 taps
  (`s-24..s-12`).
- **80 MHz is at the limit, as before**: the 155 harvested transfers
  leave no `y` clean in all three final replays (`y80` once, `y81` once,
  both once); random data gave `y80` and `y81` 0 in 5,000,000 each, and
  the tie went to `y80` (middle of the PRBS window). In verification
  transfer 16,754,160 (seed 1779033703) failed: byte 79 read `03` instead
  of `01`, IO1, labelled `WRITE`. Same signature as `y79`'s errors (IO1,
  odd byte, early edge; the `WRITE` label was wrong there too), so most
  likely a read error one step from the early edge: about 5e-8 per
  transfer. The write windows are narrower than at 75 MHz (IO0 6 taps,
  `s-20..s-15`), but the 5,000,000 writes and the `j` margins were clean.
  The taps found match the 80 MHz setting below within one tap.
- What it changed in `autocal.py`: it hadn't kept the failing transfer (it
  was only in the log) and broke the `y80`/`y81` tie by the PRBS middle,
  which leans early here: the PRBS window reaches far below the real early
  edge (`y64` vs about `y79`; at 75 MHz `y58` vs `y73`), much less above
  it. Both are fixed as described above (error list + replay commands,
  tie-break by random runs at the neighbours).
- **Replaying the verification error** (`--seed 1779033703 --only
  16754160`, 2026-12-08): 5% bad at `y80`, 15% at `y81`, **0 in 100,000
  at `y82`** with the same write taps, so a read error (the re-read is
  often wrong too, hence the `WRITE` label). Its context is `A0 81 FC
  [01]`, the same IO1 crosstalk trigger as 4366010 (`50 81 FC [01]`).
  Added to `h_known.txt`.
- **All known bad transfers together** (the run's 155 from `h80.txt` plus
  the 2 in `h_known.txt`, `--hcalibrate 2000`): **no clean `y`**. IO1 is
  bad up to `y81` (its early edge, now at `y81/y82` with this transfer),
  IO4 is bad from `y81` (one transfer, `y81`) to `y103`, then clean again
  at `y104..y108`. So IO1 needs `y >= 82` and IO4 `y <= 80`: the edges
  cross. IO4's bad stretch is not a sampling edge (the other lines are
  clean until `y103..y109`) but some transfers disturbing IO4 over a wide
  range of `y`. Reads have only one delay (DQS) for all lines and the Au
  has no output delays, so no setting fixes both: **at 80 MHz this wiring
  can't be made clean for every known transfer**; random data fails about
  once in 10-20 million transfers at the best `y`.

  ```
  IO1    78561.465897753515##############################################################9.............................2.5###############
  IO4    ................................................................................1###############8#####8.....3689################
  ```

#### Second run: IO1 and IO4 twisted with GND (2026-12-08)

Since the IO1 and IO4 edges crossed at 80 MHz, the IO1 and IO4 wires were
each twisted with a GND wire, as IO3 and CLK already were. While doing that the IO2
wire came loose; with IO2 open every loop transfer failed (about half the
bytes wrong, always bit `04` read as 0), so a run where every transfer
fails on one line is a wire, not timing. After re-seating IO2:

- **Replay of all known bad transfers** with the first run's 80 MHz
  settings (`--hcalibrate 2000 --harvest h_known.txt --harvest
  autocal_20261208_201758/h80.txt`, 162 transfers): **clean `y23..y89`**
  (67 values) instead of none. IO1 has no early edge any more (clean
  from `y1`); IO4's bad stretch starts at `y90` instead of `y81`; the early
  side is now IO2/IO6 at `y10..y22`. These transfers were harvested on the
  old wiring, so this only shows the old failures are gone; the new
  wiring's own worst transfers come from the autocal run below.

  ```
  IO1    .........................................................................................................1..4..6........2#######
  IO2    ..........46##89#31.........................................................................................................18##
  IO4    .........................................................................................7###############9##4.....3.9###########
  IO6    ##########64..21.79##3..........................................................................................................
  ```

- **`./autocal.py --rates 75,80,90 --harvest h_known.txt --keep-going`**,
  `autocal_20261208_220445/`:

| CLK    | reads: PRBS / clean in all harvested / set | write taps (`--wauto`)                               | verification (loop / writes) | margins (1M each)       |
| ------ | ------------------------------------------- | ---------------------------------------------------- | ---------------------------- | ----------------------- |
| 75 MHz | `y31..y106` / `y41..y100` / `y70`           | `j17,i0:1,i5:2,i16:4,i6:8,i11:10,i8:20,i19:40,i7:80` | 0 / 20M, 0 / 5M: **pass**    | `y68 y72 j15 j19` clean |
| 80 MHz | `y38..y95` / `y45..y88` / `y66`             | `j17,i0:1,i5:2,i18:4,i6:8,i11:10,i8:a0,i21:40`       | 0 / 20M, 0 / 5M: **pass**    | `y64 y68 j15 j19` clean |
| 90 MHz | `y40..y75` / `y59..y68` / `y63`             | `j15,i0:1,i4:2,i18:4,i5:8,i10:10,i8:a0,i22:40`       | 0 / 20M, 0 / 5M: **pass**    | `y65` clean; `y61` 1e-6 (IO7); `j13` 1e-6, `j17` 1.8e-4 (IO0) |

- **75 MHz**: 60 clean `y` values instead of 18, identical in all three
  final replays (they moved a step or two before).
- **80 MHz now passes**: 44 clean `y` values where the first run had none,
  more than 75 MHz had before. The verification used the same seed as the
  first run (1779033703), so transfer 16,754,160, which failed then, passed
  this time.
- The window grew mostly on the early side (IO1's crosstalk errors were
  the early edge), so the middle moved down: `y70` at 75 MHz (was `y81`),
  `y66` at 80 MHz (was `y80`). `y = 10500 / f - 54` no longer fits; it
  still lands inside the window.
- **90 MHz passes, at the edge of IO0's write window**: before the twist
  it had 1.8e-4 bad transfers and only `y66` left for reads. Now reads
  have 10 clean `y` values (`y59..y68`, the same in all three replays),
  and verification was clean. But IO0's write window is 2 taps wide
  (`s-15..s-14`) and `j15,i0:1` puts it at `s-15`, its edge.
  The `j` margins show it: `j13` (IO0 at `s-13`) 1 error in 1,000,000, a 0
  read as 1 at an even byte; `j17` (`s-17`) 100 errors in 562,590
  (1.8e-4), all IO0, all a 0 read as 1 at **odd** bytes. That matches IO0
  at 80 MHz on the old wiring (early edge even bytes, late edge odd bytes).
  On the read side `y61`, two steps inside the window, had one IO7 error
  in 1,000,000 (`FF` read `7F`). **90 MHz works, but with almost no
  write margin on IO0**; drift or a moved wire would push it out. IO0
  is now the weak line, as IO1 and IO4 were. The next step for 90 MHz
  would be a GND wire twisted with IO0 too.
- The write windows per line show the same thing at every rate: IO0 is the
  narrowest (75 MHz 20 taps, 80 MHz 12, 90 MHz 2), IO2 and IO6 the widest.
- The write taps changed by a few taps per line (new wiring); `i8:a0` is
  IO5 and IO7 on the same tap.
- The old harvest files (`autocal_20261208_201758/h*.txt`, `h80*.txt`,
  `h_auto.txt`) belong to the old wiring; only `h_known.txt` and this run's
  `h<f>.txt` are worth replaying now.

#### Third run: MDMA (`u2`), continuous clock (2026-12-09)

Same wiring as the second run. The first two runs used `u1`, which stalls
CLK (reads a lot, writes a little; see "Correction: `u1` stalls CLK too").
`autocal.py` now has `--access` (default `u2` = `u2,b2,x32,a2`), so this
run calibrated and verified with the clock running continuously in both
directions. `./autocal.py --rates 75,80,90 --harvest h_known.txt
--keep-going`, `autocal_20261209_182555/`, 78 minutes:

| CLK    | reads: PRBS / clean in all harvested / set | write taps (`--wauto`)                               | verification (loop / writes) | margins (1M each)       |
| ------ | ------------------------------------------- | ---------------------------------------------------- | ---------------------------- | ----------------------- |
| 75 MHz | `y25..y100` / `y43..y95` / `y69`            | `j17,i0:1,i4:2,i17:4,i5:8,i10:10,i8:20,i19:40,i7:80` | 0 / 20M, 0 / 5M: **pass**    | `y67 y71 j15 j19` clean |
| 80 MHz | `y35..y92` / `y41..y83` / `y62`             | `j16,i0:1,i4:a,i17:4,i10:10,i7:a0,i21:40`            | 0 / 20M, 0 / 5M: **pass**    | `y60 y64 j14 j18` clean |
| 90 MHz | `y47..y70` / `y59..y61` / `y60`             | `j15,i0:1,i4:2,i17:4,i3:8,i10:10,i8:20,i22:40,i7:80` | 0 / 20M, 0 / 5M: **pass**    | `y58 y62 j13` clean; `j17` 1.7e-5 (IO0) |

Compared with the second run (`u1`):

- **Reads at 90 MHz lost most of their window**: clean for all harvested
  transfers `y59..y61` (3 values) instead of `y59..y68` (10), PRBS window
  `y47..y70` instead of `y40..y75`. So the stalled clock of `u1` did help
  the reads at 90 MHz. Random data still has some room: `y58` and `y62`
  were clean in 1,000,000 loop transfers each. `y` moved by 7 after the
  first write pass (PRBS middle `y54` -> `y61`, harvested clean only
  `y61..y62`), so `autocal.py` did the write taps a second time; with
  those taps the harvested window became `y59..y61`.
- **75 and 80 MHz reads hardly changed**: 53 and 43 clean `y` values (60
  and 44 with `u1`). At 80 MHz the window moved about 4 steps down, so `y`
  is now `y62` instead of `y66`.
- **Writes hardly changed**: the per-line windows are within about a tap
  of the second run's, as expected since `u1` writes stalled much less
  than its reads. IO0 is still the narrowest line: 22 / 14 / 3 taps at
  75 / 80 / 90 MHz (20 / 12 / 2 with `u1`). All 17 `j17` errors at 90 MHz
  are IO0, a 0 read as 1 at odd bytes, as before; `j13` is now clean
  (1e-6 with `u1`).
- FIFO counters: `read full` 0 throughout; `write empty` 4-7 per million
  data phases (the occasional interrupt seen before), without errors.
- So the conclusion stands, now measured with a continuous clock: **80
  MHz has real margin on both sides, 90 MHz passes with about 3 steps for
  reads and 3 taps for IO0 writes.** A GND wire twisted with IO0 is still
  the next step for 90 MHz.
- This run's `h<f>.txt` / `w<f>.txt` are the harvest files to replay on
  this wiring from now on (with `h_known.txt`).

#### Fourth run: IO0 and IO7 twisted with GND (2026-12-10)

Two existing GND wires were (partly) twisted with the IO0 and IO7 wires,
the two lines that limited 90 MHz. `./autocal.py --rates 90` (`u3`, 256
bytes), `autocal_20261210_210803/`, 16 minutes. One write pass and one
read pass were enough this time:

| 90 MHz | third run (`u2`) | fourth run (`u3`, IO0/IO7 twisted) |
| ------ | ---------------- | ---------------------------------- |
| reads: PRBS / clean in all harvested / set | `y47..y70` / `y59..y61` / `y60` | `y43..y73` / **`y50..y68`** / `y59` |
| write taps | `j15,i0:1,i4:2,i17:4,i3:8,i10:10,i8:20,i22:40,i7:80` | `j9,i1:1,i0:a,i12:4,i6:10,i3:20,i15:40,i4:80` |
| IO0 write window | `s-16..s-14` (3 taps) | **`s-16..s1` (18 taps)** |
| IO7 write window | `s-15..s0` (16) | `s-14..s4` (19) |
| verification (loop / writes) | 0 / 20M, 0 / 5M | 0 / 20M, 0 / 5M |
| margins (1M each) | `y58 y62 j13` clean; `j17` 1.7e-5 (IO0) | **`y57 y61 j7 j11` all clean** |

- **IO0 stopped being the limit**: its write window grew from 3 to 18
  taps (14 at 80 MHz before the twist). Its late edge moved by 15 taps,
  the early edge not at all, so the extra ground removed the noise that cut
  the window off at the late side.
- **Reads gained as much**: 19 clean `y` values instead of 3, so IO0
  and IO7 also limited the read window.
- The narrowest write windows are now IO5 (`s-11..s0`, 12 taps) and IO1
  and IO3 (`s-15..s-3`, 13 each); IO2 and IO6 stay wide (46 and 40).
- `j` dropped from 15 to 9 (data taps 0..15): the window middles moved
  with the wider windows, so `--wauto` chose a different CLK tap.
- So **90 MHz (180 MB/s on the bus) now has margin in both directions**,
  close to what 80 MHz had before the twist.
- `h90.txt` (202 read) and `w90.txt` (505 write transfers) in that
  directory are the 90 MHz harvest for this wiring.

75 and 80 MHz recalibrated on the same wiring: `./autocal.py --rates
75,80` (`u3`, 256 bytes), `autocal_20261210_213241/`, 42 minutes. Both
pass, 20,000,000 loop transfers and 5,000,000 writes clean, `y` ±2 and
`j` ±2 clean. Compared with the third run (before the twist):

| | 75 MHz before | 75 MHz now | 80 MHz before | 80 MHz now |
| - | ------------- | ---------- | ------------- | ---------- |
| reads: clean in all harvested | `y43..y95` (53) | **`y29..y102` (74)** | `y41..y83` (43) | **`y33..y86` (54)** |
| IO0 write window | `s-27..s-6` (22) | **`s-28..s7` (36)** | `s-22..s-9` (14) | **`s-23..s3` (27)** |
| IO7 | `s-25..s6` (32) | `s-26..s10` (37) | `s-21..s3` (25) | `s-21..s7` (29) |
| IO1 / IO3 / IO4 / IO5 | 28 / 30 / 34 / 26 | 29 / 32 / 37 / 28 | 22 / 22 / 25 / 18 | 22 / 23 / 29 / 21 |
| narrowest line | IO0 (22) | IO5 (28) | IO0 (14) | IO5 (21) |

- The same picture at every rate: **IO0's late edge moved out by 12-15
  taps, its early edge stayed**, IO7 gained 4-5 taps, the read window
  grew by 11-21 `y` values, and the other lines changed within the
  scatter between runs (1-3 taps).
- IO0 is no longer the narrowest line at any rate; IO5 is, then IO1 and
  IO3.
- The 75 MHz write calibration took 4 harvest rounds (the windows
  stopped moving after round 2), 80 and 90 MHz needed 1.
- 100 MHz on this wiring: no clean `y` at all, so 90 MHz is the limit.

#### Fifth run: IO5 twisted with GND (2026-12-10)

A GND wire twisted with IO5, the narrowest write line at every rate
after the fourth run. 90 MHz only, with the reduced counts of "Quick
recalibration with `autocal.py`" (`--harvest h_known.txt --harvest
autocal_20261210_210803/h90.txt`, `u3`, 256 bytes),
`autocal_20261210_225251/`, 11.8 minutes. Pass, then checked with the
full-length loop run: `./loop_test.py -n 20000000 -i <result>` **0 bad
in 20,000,000** (217 s, 92,000 transfers/s). The margin runs were not
done (`--margin-xfers 0`).

Then with the default counts (2026-12-11): `./autocal.py --rates 90`
(`u3`, 256 bytes, no `--harvest`), `autocal_20261211_141142/`, 15.8
minutes. Pass: 20,000,000 loop transfers and 5,000,000 writes clean,
**`y55 y59 j8 j12` all clean** (1,000,000 each). 4 write harvest rounds,
2 read rounds. Its settings replace the quick run's.

| 90 MHz | fourth run | fifth run (IO5 twisted), quick | fifth run, full counts (2026-12-11) |
| ------ | ---------- | ------------------------------ | ----------------------------------- |
| reads: PRBS / clean in all harvested / set | `y43..y73` / `y50..y68` (19) / `y59` | `y41..y77` / `y49..y67` (19) / `y58` | `y43..y73` / `y47..y67` (21) / `y57` |
| write taps | `j9,i1:1,i0:a,i12:4,i6:10,i3:20,i15:40,i4:80` | `j10,i0:3,i13:4,i2:8,i15:10,i6:20,i16:40,i5:80` | `j10,i2:1,i0:2,i13:4,i1:8,i15:10,i5:20,i16:40,i6:80` |
| IO0 | `s-16..s1` (18) | `s-17..s-3` (15) | `s-17..s2` (20) |
| IO1 | `s-15..s-3` (13) | `s-15..s-4` (12) | `s-15..s-4` (12) |
| IO2 | `s-20..s26` (47) | `s-20..s26` (47) | `s-20..s26` (47) |
| IO3 | `s-15..s-3` (13) | `s-16..s0` (17) | `s-16..s-1` (16) |
| IO4 | `s-12..s7` (20) | **`s-13..s23` (37)** | **`s-13..s23` (37)** |
| IO5 | `s-11..s0` (12) | **`s-12..s4` (17)** | **`s-13..s3` (17)** |
| IO6 | `s-13..s26` (40) | `s-13..s26` (40) | `s-13..s26` (40) |
| IO7 | `s-14..s4` (19) | `s-15..s5` (21) | `s-15..s7` (23) |

- **IO4 gained most, not IO5**: 17 taps, all on the late edge (the
  pattern of IO0 after its twist). IO4 and IO5 run next to each other, so
  the ground on IO5 also took noise off IO4. IO5 itself gained 5.
- IO0 seemed to lose 3 taps on the late side in the quick run, but the
  full run has it at 20 taps (`s-17..s2`), so that was scatter between
  runs. IO0's late edge is the one the harvest moves most: in the full
  run from `s21` (round 1) to `s2` (round 4).
- The quick and full runs agree within 1-2 taps on every other line and
  within 1 on `y`, so the quick recalibration was good enough here; the
  full run adds the margin proof.
- **Reads unchanged** (19-21 clean `y` values): they are limited by IO0
  and IO7, which this twist didn't touch.
- The narrowest write line is now **IO1** (12 taps), already twisted.
  The only lines without a twist, IO2 and IO6, are the widest, so
  another plain twist has little left to gain.

75 and 80 MHz recalibrated on this wiring (2026-12-11) with the default
counts: `./autocal.py --rates 75,80` (`u3`, 256 bytes),
`autocal_20261211_131848/`, 40 minutes. Both pass: 20,000,000 loop
transfers and 5,000,000 writes clean, `y` ±2 and `j` ±2 clean. `j` is
unchanged (12 and 11). Compared with the fourth run:

| | 75 MHz fourth run | 75 MHz fifth run | 80 MHz fourth run | 80 MHz fifth run |
| - | ----------------- | ---------------- | ----------------- | ---------------- |
| reads: clean in all harvested / set | `y29..y102` (74) / `y65` | `y32..y102` (71) / `y67` | `y33..y86` (54) / `y59` | `y33..y88` (56) / `y60` |
| IO0 | `s-28..s7` (36) | `s-28..s5` (34) | `s-23..s3` (27) | `s-24..s4` (29) |
| IO1 | `s-26..s2` (29) | `s-26..s3` (30) | `s-21..s0` (22) | `s-21..s-1` (21) |
| IO2 | `s-30..s30` (61) | `s-30..s30` (61) | `s-27..s29` (57) | `s-26..s28` (55) |
| IO3 | `s-26..s5` (32) | `s-27..s6` (34) | `s-21..s1` (23) | `s-22..s3` (26) |
| IO4 | `s-23..s13` (37) | **`s-23..s31` (55+)** | `s-18..s10` (29) | **`s-19..s29` (49)** |
| IO5 | `s-22..s5` (28) | **`s-23..s9` (33)** | `s-18..s2` (21) | **`s-19..s6` (26)** |
| IO6 | `s-26..s31` (58) | `s-26..s31` (58) | `s-21..s30` (52) | `s-21..s31` (53) |
| IO7 | `s-26..s10` (37) | `s-26..s10` (37) | `s-21..s7` (29) | `s-21..s8` (30) |
| narrowest line | IO5 (28) | IO1 (30) | IO5 (21) | IO1 (21) |

- **The same picture as at 90 MHz**: IO4 gained 18-20 taps, all on the
  late edge (at 75 MHz up to the end of the scan, `s31`), IO5 4-5 taps on
  the late edge. The other lines moved within the scatter between runs
  (1-3 taps).
- **IO1 is now the narrowest line at every rate**; at 80 MHz it is no
  wider than IO5 was (21 taps), so the narrowest window didn't grow there,
  at 75 MHz it grew from 28 to 30.
- **Reads unchanged** within the scatter (71 and 56 clean `y` values), as
  at 90 MHz.
- Both rates took 4 write harvest rounds (the windows stopped moving
  after round 3), where 80 MHz needed 1 in the fourth run.

### Checking a change without recalibrating

After a significant change to the Au design (for example the f_8 opcode
decode of 2026-12-09) on the same wiring, this checks it with the current
settings (see "Recommended settings per CLK rate" below), without running
the calibration again. The write taps, `j` and `y` stay valid as long as
the I/O timing in `timing.sh` (write setup/hold, read clock-to-out) is
unchanged. Run the steps in order and stop at the first that fails
(`quicktest.sh` runs all four):

| Step | CLK    | command                                                                                                          | expected                                       |
| ---- | ------ | ---------------------------------------------------------------------------------------------------------------- | ---------------------------------------------- |
| 1    | 10 MHz | `./loop_test.py -n 10000 -i f10,l8,q1,k1,y64,u1`                                                                 | clean, always                                  |
| 2    | 75 MHz | `./loop_test.py -n 1000000 -i f75,l8,q1,k1,y70,u1,j17,i0:1,i5:2,i16:4,i6:8,i11:10,i8:20,i19:40,i7:80`             | clean                                          |
| 3    | 80 MHz | `./loop_test.py -n 1000000 -i f80,l8,q1,k1,y66,u1,j17,i0:1,i5:2,i18:4,i6:8,i11:10,i8:a0,i21:40`                   | clean                                          |
| 4    | 90 MHz | `./loop_test.py -n 1000000 -i f90,l8,q1,k1,y63,u1,j15,i0:1,i4:2,i18:4,i5:8,i10:10,i8:a0,i22:40`                   | clean, or a rare IO0/IO7 error (no margin)     |

- **10 MHz** has no timing to speak of, so an error there is a logic or
  format error (the change itself, a `DUMMY` mismatch, a wrong build) or a
  loose wire, not timing. Don't go on to the higher rates before it is
  clean.
- **1,000,000 transfers** (256 bytes each way) take well under a minute at
  75-90 MHz: enough to catch a broken change or a shifted window, which
  fails every transfer or a large fraction of them. It does not prove the
  last bit of margin; for that, the 20,000,000-transfer verification of
  "Calibrating from scratch" step 6.
- **90 MHz** has 1e-6 errors one tap away from its settings (IO0 writes,
  IO7 reads), so a single error in 1,000,000 there is not by itself a sign
  that the change broke something; many are.
- The table uses `u1` (CPU FIFO access) with the `u1`-calibrated settings.
  The same four steps with MDMA and the settings of "Recommended settings
  per CLK rate" (`u2`-calibrated, 2026-12-09): `quicktest_u3.sh` (`u3`:
  the CPU stays off the bus during the data phase, continuous CLK, TIME
  line only; the one to use) and `quicktest_u2.sh` (`u2`: also prints the
  FIFO counters, but its SR polling costs ~2 % CLK stalls at 90 MHz on
  4 KB transfers; at 256 bytes the two are within noise). Both ran clean
  (1,000,000 at each of 75/80/90 MHz).
- If 75 or 80 MHz fail but 10 MHz is clean, compare `timing.sh` with the
  table in "Timing": if the I/O numbers moved, recalibrate (from step 3 of
  "Calibrating from scratch").

### Quick recalibration with `autocal.py` (reduced counts)

When the quick test above fails at 90 MHz (or a wire was touched) and the
full `./autocal.py --rates 90` (16 minutes on 2026-12-10) is more than
needed, the same steps run with about 10x fewer transfers, the known bad
reads replayed and no margin runs:

```
./autocal.py --rates 90 --harvest h_known.txt --harvest autocal_20261210_210803/h90.txt \
  --read-cal 1000 --write-cal 2000 --auto-xfers 200000 --wauto-xfers 100000 \
  --verify-loop 2000000 --verify-write 500000 --margin-xfers 0
```

| parameter                   | quick     | default   | what it sets                                       |
| --------------------------- | --------- | --------- | -------------------------------------------------- |
| `--harvest`                 | 2 files   | none      | known bad read transfers, replayed in every step 3 |
| `--read-cal`                | 1000      | 5000      | step 1: PRBS reads per `y` (y1..y128)              |
| `--write-cal`               | 2000      | 10000     | step 2: PRBS writes per skew value (s-31..s31)     |
| `--wauto-xfers`             | 100000    | 1000000   | step 2: PRBS writes per write harvest run          |
| `--auto-xfers`              | 200000    | 2000000   | step 3: loop transfers per read harvest run        |
| `--verify-loop`             | 2000000   | 20000000  | step 5: loop transfers at the final settings       |
| `--verify-write`            | 500000    | 5000000   | step 5: PRBS writes at the final settings          |
| `--margin-xfers`            | 0         | 1000000   | step 5: margin runs at `y`±2, `j`±2 (0 = none)     |

- **11.8 minutes** at 90 MHz (`autocal_20261210_225251/`), against 16 for
  the default counts: not much shorter. Most of the time is the read
  harvest's final replays, which these counts leave at the default
  (`--auto-reads 2000`: 409 harvested transfers x 2000 reads x 128 `y` x 3
  replays, about 7 of the 12 minutes). The step 5 verification took
  under a minute. Adding `--auto-reads 200` should cut those replays
  to under a minute (not tried yet), at the cost of seeing only failures
  that hit at least once in 200 reads of a known bad transfer.
- **Less proof**: errors rarer than about 1 in 10^6 can be missed. That is
  acceptable at 90 MHz since the IO0/IO7 twist (19 clean `y` values, write
  windows of 12+ taps), not without that margin. Follow it with
  `./loop_test.py -n 20000000 -i <the final -i>` (about 6 minutes) before
  relying on the result, and copy the new settings into `quicktest_u3.sh`.
- `--harvest` takes read transfers only. The 90 MHz bad writes
  (`autocal_20261210_210803/w90.txt`) are replayed only by
  `./loop_test.py --wauto --wharvest autocal_20261210_210803/w90.txt ...`.
- An older `h90.txt` can still be replayed after a wiring change: it only
  adds known bad transfers to the replays. That is what the
  2026-12-10 22:52 run after the IO5 twist did. A run's `h90.txt` holds
  only the transfers that run newly harvested, so give later runs every
  earlier `h90.txt` as its own `--harvest`.
- For other rates the same counts apply; drop the `h90.txt` harvest or use
  that rate's file.

### Calibrating from scratch

For new wiring, another board or another CLK rate (8 lines, DQS). The
commands below use `u1` as they were run on 2026-12-08; use
`u2,b2,x32,a2` instead for a continuously running clock (see "Correction:
`u1` stalls CLK too"), as `autocal.py` does by default since 2026-12-09. Everything runs from this directory with `loop_test.py`; give the
command lines one at a time and look at each result before going on.

1. **Flash both sides**: the Au with this design (loop, PRBS, status and
   input-delay opcodes), the Nucleo with `Nucleo_OSPI_DTR`. At power-up the
   Au's IO inputs have tap 12 and CLK tap 0 (`IN_DELAY` / `CLK_DELAY` in
   `alchitry_top.sv`).
2. **Check the basics slowly**:
   `./loop_test.py -n 1000 -i f10,l8,q1,k1,y64,u1`. It must be clean;
   if not, check the wiring and the bring-up steps above.
3. **Read window (PRBS)** at the target rate, starting from the fit
   `y = 10500 / f(MHz) - 54` (e.g. `y77` at 80 MHz):
   `./loop_test.py --calibrate 5000 --cal-only -i f80,l8,q1,k1,y77,u1`.
   Note the `y` it sets: the next step needs working reads.
4. **Write deskew**, per line:
   `./loop_test.py --wcalibrate 10000 --cal-only -i f80,l8,q1,k1,y<3>,u1`.
   It prints the result as `-i` values (`j<clk>,i<tap>:<mask>,...`); keep
   them in every later `-i`. A narrow window for one line (IO0 here) shows
   where the wiring is worst. Or, with harvesting at the write edges too
   (see "Automatic write calibration"):
   `./loop_test.py --wauto --cal-only -i f80,l8,q1,k1,y<3>,u1`.
5. **Read window (harvested)** with those taps, since `j` moves the read
   window:
   `./loop_test.py --auto --cal-only --save h<f>.txt -i f80,l8,q1,k1,y<3>,u1,<4>`.
   About 10 minutes. Keep the file: later runs on the same wiring can
   replay it with `--harvest h<f>.txt` (with any other known bad
   transfers, as `h_known.txt` here); `--auto` never reads harvest files
   by itself (see "Harvest files"). Check that round 2 found nothing new
   and how many `y` values are clean in all; fewer than about 3 means the
   rate is too high for the wiring. If none is, `--auto` sets the `y`
   with the fewest bad reads in the final replays and says `NOT CLEAN`
   (it prints the sums per `y`); check that `y` with a long random run.
6. **Verify** at the `y` and taps found:
   `./loop_test.py -n 20000000 -i <the final -i>` (about 6 minutes at
   80 MHz) for loop transfers, and `--mode write -n 1000000` for writes
   alone. Optionally check the write margin with `--mode write` at `j` 4
   steps lower and higher (the `i` values unchanged): both should still be
   (nearly) clean. (`--wauto` has already found the real write edges.)

Steps 4 and 5 can run in one command (`--wcalibrate 10000 --auto` or
`--wauto --auto`, see
"Which calibration sets what" below); doing them apart shows each result
before the next step depends on it. After a change to the wiring, start
again at step 3; after changing only `j` or `i` by hand, repeat step 5.

### Recommended settings per CLK rate

With MDMA (`u2`, continuous clock in both directions) and IO1 and IO4
twisted with GND, `autocal.py` found (2026-12-09, see "Third run: MDMA
(`u2`), continuous clock"); 20,000,000 loop transfers and 5,000,000 PRBS
writes clean at each rate. The settings below use `u3` instead of `u2`
(same MDMA, but the CPU doesn't poll SR during the data phase): at 90 MHz
and 4096 bytes `u2`'s polling cost ~2 % CLK stalls (TIME excess read
1020 / write 1174 ns, `u3` 605 / 758 ns, the same as at 64 bytes). Same
data path, so the calibration holds; `u2` only for its FIFO counters.
`quicktest_u3.sh` runs these three (plus 10 MHz), `quicktest_u2.sh` the
same with `u2`.

Since 2026-12-11, with IO0, IO7 and IO5 twisted with GND as well
("Fourth run: IO0 and IO7 twisted with GND", "Fifth run: IO5 twisted
with GND"; `u3`):

- **80 MHz: `-i f80,l8,q1,k1,y60,u3,b2,x32,a2,j11,i1:9,i0:2,i12:4,i16:50,i4:a0`**,
  56 clean `y` values (`y33..y88`), narrowest write window 21 taps (IO1),
  all `y` ±2 and `j` ±2 clean.
- **75 MHz: `-i f75,l8,q1,k1,y67,u3,b2,x32,a2,j12,i0:3,i12:4,i1:8,i16:10,i5:20,i14:40,i4:80`**,
  71 clean `y` values (`y32..y102`), narrowest write window 30 taps (IO1),
  all `y` ±2 and `j` ±2 clean.
- **90 MHz: `-i f90,l8,q1,k1,y57,u3,b2,x32,a2,j10,i2:1,i0:2,i13:4,i1:8,i15:10,i5:20,i16:40,i6:80`**
  (180 MB/s on the bus, `autocal_20261211_141142/`): 21 clean `y` values
  (`y47..y67`), narrowest write window 12 taps (IO1), all `y` ±2 and
  `j` ±2 clean. The quick recalibration before it
  (`autocal_20261210_225251/`) gave
  `y58,j10,i0:3,i13:4,i2:8,i15:10,i6:20,i16:40,i5:80`, also clean in
  20,000,000 loop transfers.

Before the IO5 twist (2026-12-10, IO0 and IO7 twisted; all margins
clean):

- 80 MHz: `-i f80,l8,q1,k1,y59,u3,b2,x32,a2,j11,i1:9,i0:2,i12:4,i7:10,i3:20,i15:40,i4:80`,
  54 clean `y` values (`y33..y86`), narrowest write window 21 taps (IO5).
- 75 MHz: `-i f75,l8,q1,k1,y65,u3,b2,x32,a2,j12,i1:9,i0:2,i12:4,i7:10,i3:20,i14:40,i4:80`,
  74 clean `y` values (`y29..y102`), narrowest write window 28 taps (IO5).
- 90 MHz: `-i f90,l8,q1,k1,y59,u3,b2,x32,a2,j9,i1:1,i0:a,i12:4,i6:10,i3:20,i15:40,i4:80`,
  19 clean `y` values (`y50..y68`), narrowest write window 12 taps (IO5).

Before the IO0/IO7 twist (2026-12-09):

- 80 MHz: `-i f80,l8,q1,k1,y62,u3,b2,x32,a2,j16,i0:1,i4:a,i17:4,i10:10,i7:a0,i21:40`,
  43 clean `y` values (`y41..y83`), `y` ±2 and `j` ±2 clean.
- 75 MHz: `-i f75,l8,q1,k1,y69,u3,b2,x32,a2,j17,i0:1,i4:2,i17:4,i5:8,i10:10,i8:20,i19:40,i7:80`,
  53 clean `y` values (`y43..y95`), margins clean.
- 90 MHz: `-i f90,l8,q1,k1,y60,u3,b2,x32,a2,j15,i0:1,i4:2,i17:4,i3:8,i10:10,i8:20,i22:40,i7:80`,
  3 clean `y` values (`y59..y61`), IO0 write window 3 taps (`j17`
  1.7e-5). Works, without margin.

`quicktest_u3.sh` / `quicktest_u2.sh` use the new settings.

SDR data (`s2`, sample shift; 2026-12-11, "SDR on hardware"; `u3`,
current wiring). `quicktest_sdr_rates.sh` runs these three:

- **100 MHz: `-i f100,s2,q0,l8,k2,y68,u3,b2,x32,a2,j0,i15`**, full
  counts, 100 clean `y` values (`y19..y118`), every write line clean
  over `s0..s31`, all margins clean.
- **120 MHz: `-i f120,s2,q0,l8,k2,y92,u3,b2,x32,a2,j0,i15`**, reduced
  counts, `y56..y128` (late edge beyond the sweep).
- **140 MHz: `-i f140,s2,q0,l8,k2,y103,u3,b2,x32,a2,j0,i13:89,i11:2,i15:54,i14:20`**,
  full counts, 41 clean `y` values (`y83..y123`), narrowest write window
  24 taps (IO1), all margins clean.

Before that, with `u1` (2026-12-08, "Second run: IO1 and IO4 twisted with
GND"; not a continuous clock: reads stall a lot, writes a little):

- **80 MHz: `-i f80,l8,q1,k1,y66,u1,j17,i0:1,i5:2,i18:4,i6:8,i11:10,i8:a0,i21:40`**,
  44 clean `y` values (`y45..y88`), 20,000,000 loop transfers and
  5,000,000 writes clean, `y` ±2 and `j` ±2 clean.
- **75 MHz: `-i f75,l8,q1,k1,y70,u1,j17,i0:1,i5:2,i16:4,i6:8,i11:10,i8:20,i19:40,i7:80`**,
  60 clean `y` values (`y41..y100`), same verification, all clean.
- **90 MHz: `-i f90,l8,q1,k1,y63,u1,j15,i0:1,i4:2,i18:4,i5:8,i10:10,i8:a0,i22:40`**
  (180 MB/s on the bus), 10 clean `y` values (`y59..y68`), 20,000,000 loop
  transfers and 5,000,000 writes clean, but IO0's write window is only 2
  taps: `j13` 1e-6, `j17` 1.8e-4. Works, without margin.

80 MHz is the rate to use; 90 MHz needs better wiring on IO0 to be more
than a lucky calibration.

The rest of this section is from before that change (IO1 and IO4 not
twisted).

With `u1` (meant as a continuously running clock, see the correction) the 80 MHz setting was
**`-i f80,l8,q1,k1,y80,u1,j18,i0:1,i2:2,i18:4,i5:8,i9:10,i8:20,i23:40,i7:80`**
(2026-12-08): the write taps from `--wauto` (every line in the middle of
its harvested write window, see "First run at 80 MHz"), and `y80`, which
passed 20,000,000 random loop transfers where `y79` had 2 errors (see
"Reads with the new taps": no `y` is clean for every harvested read
transfer at 80 MHz). 5,000,000 PRBS writes (`--mode write`) clean too.
**It is not error-free**: in `autocal.py`'s run `y80` had 1 error in
20,000,000 (IO1 crosstalk, transfer 16754160 above), and no `y` is clean
for all known bad transfers (IO1 needs `y >= 82`, IO4 `y <= 80`). Expect
about one bad transfer in 10-20 million at 80 MHz; use 75 MHz where that
matters.
`y82` (where IO1's harvested failures stop) is worse: **5 errors in
20,000,000** (seed 1, 2026-12-08), all a lone 0 read as 1 in an
otherwise all-ones byte (`EF` -> `FF` on IO4 twice, `FD` -> `FF` on IO1
three times, one labelled `WRITE`), all at **even** bytes. The IO1
errors at the early side (`y79..y81`) were all at odd bytes. So `y80`
stays. The five are in `h_known.txt`.

At 75 MHz `autocal.py` found
**`-i f75,l8,q1,k1,y81,u1,j18,i0:1,i2:2,i18:4,i4:8,i7:30,i20:40,i5:80`**
(2026-12-08): 20,000,000 loop transfers and 5,000,000 writes clean, `y`
±2 and `j` ±2 clean, 18 clean `y` values (see "First run: 75 and 80 MHz").

The previous setting was **`-i f80,l8,q1,k1,y80,u1,i0,j17,i2:fe,i4:30`**
(the table below explains its values): the middle of `y78..y82`,
the `y` values that all 335 harvested transfers leave clean (2026-12-08,
see "Harvesting at 80 MHz" above), 2 steps from each edge; 20,000,000
loop transfers clean (5.1 GB each way, 2026-12-08). `y81` and `y83`
each passed 20,000,000 random loop transfers, but `y83` is already past the
late edge for 2 harvested transfers. The table below is older.

What each value does (applied left to right, so later `i` values
override earlier ones):

| value   | side   | meaning                                                                                                                                   |
| ------- | ------ | ----------------------------------------------------------------------------------------------------------------------------------------- |
| `f80`   | Nucleo | CLK 80 MHz (PLL2R at 160 MHz, OCTOSPI prescaler 2)                                                                                        |
| `l8`    | Nucleo | data on 8 lines (the instruction is always 1 line, SDR)                                                                                   |
| `q1`    | Nucleo | reads are sampled on the Au's DQS strobe, not on the H7's own clock                                                                       |
| `k1`    | Nucleo | delay block tap (phase) 1; the delay is about `k` x the unit delay                                                                        |
| `y80`   | Nucleo | delay block unit delay 79 on DQS: where the H7 samples each read transfer. Reads only; found by calibration                               |
| `u1`    | Nucleo | 32-bit FIFO accesses by the CPU: far fewer CLK stalls than `u0` (the HAL's byte accesses), but reads still stall a lot; `u2` = MDMA |
| `i0`    | Au     | input delay (IDELAY, 78 ps per tap) of all IO lines to tap 0                                                                              |
| `j17`   | Au     | CLK input delay 17 taps (~1.3 ns): the Au samples writes later, and its read data and DQS go out later                                    |
| `i2:fe` | Au     | IO1..IO7 (hex mask `fe`) to tap 2; IO0 stays at 0                                                                                         |
| `i4:30` | Au     | IO4 and IO5 (mask `30`) to tap 4                                                                                                          |

The last four are the write deskew: skew `s` = data tap - CLK tap is -17
for IO0, -13 for IO4/IO5 and -15 for the other lines (a larger `s` makes the
Au sample earlier). Not given, so at their defaults: `d8` (8 dummy cycles,
must match `DUMMY` on the Au) and `w196` (a warmup read after each setup).

Which calibration sets what:

- **Reads** (Au -> Nucleo): only `y` (and `k`), one delay on DQS for all
  lines: `--calibrate`, `--pcalibrate`, `--hcalibrate`, `--auto`. Reads
  can't be deskewed per line (see "85 and 90 MHz").
- **Writes** (Nucleo -> Au): the Au's `i` taps per line and its CLK tap
  `j`: `--wcalibrate`, with PRBS writes only, so its edges may be as
  optimistic as the PRBS read edges were; `--wauto` adds harvesting at the
  write edges (see "Automatic write calibration").
- **`j` moves the read window too** (the Au's read data and DQS go out
  later), so recalibrate `y` after changing `j`: the window `y78..y82`
  holds for `j17`.
- Both in one go: `./loop_test.py --wcalibrate 10000 --auto --harvest
h_known.txt --cal-only -i f80,l8,q1,k1,y80,u1`. The write calibration
  runs first and reads its results back at the `y` from `-i`, so that `y`
  must already work for reads. It prints its own `-i` values for `j` and
  `i`; `--auto` prints the line with the new `y`. The same with write
  harvesting: `--wauto --auto` (`--wauto` instead of `--wcalibrate`;
  then `--auto`'s line also has the new taps).

These were all found with the HAL's byte-by-byte FIFO access (`u0`), so
CLK stalled between data cycles (see the previous section). With `u1`
reads still pass at 80 MHz, but writes only up to 60 MHz (`u1` is not a
fully continuous clock either, see "Correction: `u1` stalls CLK too").

| CLK     | MB/s | settings (`l8 q1`, `w196`) | likely window                                          | data                                              | setup       | basis                                                                                                       |
| ------- | ---- | -------------------------- | ------------------------------------------------------ | ------------------------------------------------- | ----------- | ----------------------------------------------------------------------------------------------------------- |
| 10 MHz  | 20   | `q0 y0`, or `q1 k1 y64`    | not critical (`q1` needs `y` > 0)                      | ramp                                              | A           | 20-100 lines                                                                                                |
| 50 MHz  | 100  | `q0 k1 y64`                | `y32..y128`                                            | ramp                                              | A           | 50 lines each                                                                                               |
| 70 MHz  | 140  | `k1 y96`                   | `y88..y104`                                            | random                                            | A           | 10000                                                                                                       |
| 75 MHz  | 150  | `k1 y88`                   | `y76..y100`                                            | random                                            | B           | 2 x 10000                                                                                                   |
| 80 MHz  | 160  | **`k1 y80`**               | `y72..y88` in long runs (`y48..y92` in 1000-line runs) | random                                            | C           | `y80` 2 x 10000 lines, 2 x 1,000,000 and 48,580,114 (46 min) loop transfers clean; `y68`, `y92` ~1e-5..1e-4 |
| 90 MHz  | 180  | `k1 y64`                   | none: 1.8e-4 errors per transfer                       | random                                            | C           | 2 x 10000 lines; 261,030 loop transfers: 47 bad                                                             |
| 100 MHz | 200  | `k1 y62`                   | `y48..y76`                                             | ramp only; random best 185/200; loop `y50` 1.4e-3 | A (loop: C) | 1000                                                                                                        |
| 110 MHz | 220  | `k1 y52`                   | `y48..y56`                                             | ramp only; random best 178/200                    | A           | 2 x 10000                                                                                                   |
| 120 MHz | -    | fails (WRITE and READ)     | -                                                      | -                                                 | A           | -                                                                                                           |

Setup: **A** = unused Ft board stacked between the Au and the Br, original
GND wires; **B** = Br directly on the Au; **C** = B plus one extra GND wire,
twisted with IO3 (the current setup). Random data runs use `e1`, so writes
are checked with random data too; lines are 196 bytes from 75 MHz on.

- The windows at 70 and 75 MHz were measured before the extra GND wire.
  70 MHz wasn't measured again; 75 MHz was, with the calibrated write
  taps and more GND wires: `y43..y95` (see the settings above).
- After the GND change 100 MHz got only one random-data run, a loop run
  at `y50` (1.4e-3 per transfer, "Loopback runs"); no `y` sweep with
  random data at 100 MHz, and 110 MHz not at all (start at `y48..y56`).
- 80 MHz is the realistic limit: no error in 2 x 1,000,000 loop
  transfers at `y80`, nor in a 46-minute run of 48.6 million (12.4 GB each
  way, error rate below about 1.5e-11 per bit), with about 8 `y` steps of margin each way (`y68` and
  `y92` already show 1e-5..1e-4). 90 MHz may or may not work, depending on the
  wiring (see "Loopback runs" above).

## What this means in practice

Findings from one board at one temperature, on jumper wires, with an FPGA
as the OSPI device (results under "Bring-up" above). In short: octal DTR works, with any
data, up to 80 MHz with DQS on this wiring, after adding one GND wire
twisted with IO3 (75 MHz without it), **but only while the HAL's byte-by-byte
FIFO access makes CLK stall between data cycles**. With `u1` (2026-12-07,
32-bit FIFO access; meant as a continuous clock, but reads still stall a
lot and writes a little, see "Correction: `u1` stalls CLK too") reads
still pass at 80 MHz, writes only up to 60 MHz (see "PRBS tests and a
continuously running clock"). With MDMA (`u2`, 2026-12-09, 32-byte read
requests, `a2` CPU head on writes) both directions run continuously up
to 90 MHz, and the recommended settings pass 1,000,000 loop
transfers at 75/80/90 MHz with it; recalibrated with MDMA (2026-12-09)
they pass 20,000,000 loop transfers and 5,000,000 writes per rate, and
4 KB transfers need the same settings (2026-12-10). 90 MHz may
or may not work depending on the wiring (1.8e-4 errors per transfer here,
stalled clock). 100-110 MHz passes long runs with friendly data and fails
with random data.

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
no `y` was clean at 80-110 MHz (before the GND wire twisted with IO3). Ramps and text rarely put a single short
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

With the original GND wires these windows didn't overlap at 80 MHz and up.
One extra GND wire, twisted with IO3, changed that: 80 MHz got a window
(about `y72..y88` over millions of transfers) and 90 MHz almost none. Ground is the weak point of a jumper
wire setup. On a real board: solid
ground plane, short equal-length traces, ground between the signals, series
termination; then the 100+ MHz the H7 is rated for becomes realistic.

**4. Do a dummy read after every OCTOSPI reconfiguration.** After a clock
or delay block change the first read had different latency (shifted by a
cycle), at 10 MHz with DQS and from 75 MHz up. A 2-byte throwaway read was
not always enough, a full-length one was (`w196`). Flash drivers often hide
this by reading the ID or SFDP first. Root cause unknown; it may come from
setting the delay block by hand, without its calibration.

**5. Writes looked like the easy direction, but weren't.** All the write
results in this point were with CLK stalling between data cycles (HAL
byte-by-byte FIFO access). With `u1` (far fewer stalls, not none), writes
fail from 70 MHz (60 MHz clean): see "PRBS tests and a continuously
running clock".
A test whose software is slower than the bus doesn't measure the bus.
With DHQC the H7 shifts its outputs by
a quarter cycle, so the data arrives centred on the clock edges. With
random data (Nucleo `e1`: write back what was read) writes were clean at
70 MHz (1000 lines), 75, 80 and 90 MHz (2 x 10000 lines each) and 100 MHz (438 lines, while reads failed 1 line in
15), and failed 3 lines in 1000 at 110 MHz: a 0 read as 1 on IO4/IO5. With
the fox text they had passed up to 110 MHz; at 120 MHz the FPGA's input
timing was the limit, not the H7. The much longer `loop_test.py` runs
found errors at 90 and 100 MHz too, but can't reliably say in which
direction (see "Loopback runs").

**6. 999/1000 is not a pass for a product.** One failing line in 1000 is a
1e-3 error rate. A product needs zero errors over billions of transfers,
over temperature and supply. So: run well inside the window, centre the
delay, calibrate at startup, and use CRC or read-back where data matters.

**7. FPGA as the OSPI device.** Check the differential pair partner of NCS
and CLK: here a data line glitched NCS through its pair partner (fixed with
a chip-select glitch filter). An FPGA's clock-to-out (3-8 ns) is much worse
than a memory chip's, so an FPGA peripheral needs DQS even more.

Bottom line: on jumper wires with an extra GND wire twisted with IO3, octal
DTR with DQS is reliable for any data at 80 MHz (`k1 y80`, window about
`y72..y88`, 48.6 million random 256-byte loop transfers in 46 minutes, plus 2 x 1,000,000, without an
error), **with the HAL's stalling FIFO access**. With `u1` (32-bit FIFO
access, far fewer stalls), reads still hold at 80 MHz but writes only up
to 60 MHz, with the Au's fixed input delay. With the write sampling
calibrated (data and CLK IDELAYs, IO0 6 taps later than the other lines;
"Write calibration" above), 80 MHz is clean in both directions with `u1`
too (1,000,000 loop transfers). `u1` turned out not to be a continuous
clock (reads stall a lot, writes a little; "Correction: `u1` stalls CLK
too"); with MDMA (`u2`, 32-byte read requests) both directions run
continuously up to 90 MHz, and the recommended settings pass 1,000,000
loop transfers at 75/80/90 MHz with it; recalibrated with MDMA they pass
20,000,000 loop transfers and 5,000,000 writes per rate.
With the stalled clock, 80 MHz is the realistic limit of this setup. 90 MHz (`k1 y64`) may or may
not work depending on the wiring: it passed 2 x 10000 random lines, but
the loop test found 1.8e-4 errors per transfer.

Update 2026-12-08: with IO1 and IO4 each twisted with a GND wire as well,
and `u1` (not fully continuous, see the correction) with calibrated write taps, `autocal.py` found
**80 MHz clean with margin** (44 clean `y` values, 20,000,000 loop
transfers and 5,000,000 writes clean, `y` ±2 and `j` ±2 clean), and
**90 MHz clean in verification but without write margin** (IO0's write
window 2 taps wide). See "Second run: IO1 and IO4 twisted with GND".
Each GND wire twisted with the worst line moved the limit up: the ground
return limits this setup. Settings for every rate
tried: "Recommended settings per CLK rate" above. For another rate, start at
`y = 10500 / f(MHz) - 54` and sweep. The higher rates need a proper board,
not other settings.

Update 2026-12-10: with IO0 and IO7 twisted with GND too, **90 MHz has
margin** (MDMA, continuous clock): IO0's write window went from 3 to 18
taps, the read window from 3 to 19 `y` values, and all margins are clean
("Fourth run: IO0 and IO7 twisted with GND"). 75 and 80 MHz gained as
much (80 MHz: 54 clean `y` values, IO0 27 taps); 100 MHz still has no
clean `y`. One more GND twist, one more
step up: this confirms that the ground return sets the limit.
