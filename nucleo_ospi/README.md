# Octal SPI (OCTOSPI) between the Au and a NUCLEO-H723ZG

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
| IO2    | A3        | T7       | PE2        | CN9-14 (not CN10-25) |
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
  synchronised. Its rising edge tells the system side a transaction ended,
  and the SCK-domain status (last_rd, last_wr, rx_count) is stable from then
  on, because NCS doesn't reset it.
- **NCS** asynchronously sets `fresh` (so the first falling edge starts a
  new instruction) and presets the I/O cells' output and tristate registers.
  Those two registers share one set/reset input, so both need the same preset.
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
| `./serial_test.py -n 100 --nucleo auto` | round trip with READ and WRITE checks     |

The testbench drives the whole top level with a serial port model and an
OCTOSPI controller model (1 ns wires each way). For 1, 4 and 8 lines, with
and without sample shift, it runs the serial_test.py sequence: line, DRQ,
read, write, echo. A last round reads 196 bytes and writes 256, which fills
the echo FIFO. It passes, and it fails as expected when the dummy count
doesn't match.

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
  its slow-corner estimate. Going past this needs DQS: the Au sends a strobe
  along with the data, so the round trip stops mattering (bring-up step 4).
- The tristate enable is slower than the data (3.1 ns vs 2.8 ns through the
  output buffer). It turns on a cycle early and has a 2-cycle multicycle
  constraint.
- Write data (Nucleo -> Au) has margin to spare. The internal 140 MHz
  failure is the half-cycle path from the IO input registers to the opcode
  decoder, which only matters above the read limit.

## Bring-up

1. Wire it up, `./build.sh -f`, then flash Nucleo_OSPI.
2. 10 MHz, `l1`: run `./serial_test.py -n 20 --nucleo auto`.
3. `l4`, then `l8`, still at 10 MHz.
4. `s1`, then raise CLK: `f25`, `f50`, `f75`, `f90`... and find the limit for
   each bus width.
5. Later: DQS (C9 -> PB2) and DTR.

`f`, `l` and `s` are Nucleo_OSPI serial commands. Send them with a serial
monitor, then close it before running `serial_test.py --nucleo`, which needs
the port to itself. They last until the Nucleo resets.

### Why no DQS yet

- **Bring-up order.** Nothing has run on hardware yet. A first failure is
  easier to debug in plain SDR than with SDR + DQS + DTR all at once. Only the
  pins are reserved (C9 -> PB2), so nothing needs rewiring later.
- **DQS alone gains little.** DS13313 only gives DQS figures for DTR (100 MHz,
  against 87 MHz for DTR without DQS). SDR without DQS already reaches about
  97 MHz with `s1`. The real gain is DTR, two transfers per clock (about
  200 MB/s on 8 lines), and DQS is what makes DTR reliable at that rate.
  Whether the H723 uses DQS in SDR mode at all is still to be checked in
  RM0468.
- **It changes both sides.**
  - Au: DDR I/O registers, the transfer logic redone for two transfers per
    cycle, and a DQS output aligned with the data.
  - Nucleo: PB2 as DQS, DQS and DTR enabled in the commands, DHQC on, and
    maybe delay-block tuning.

  A working SDR version is the baseline to compare against.
- **The wiring will probably limit first.** sck_sv stopped at 88 MHz on
  jumper wires. Around 100 MHz, octal DTR will likely need a short ribbon
  cable with grounds and series resistors before DQS makes a difference.
