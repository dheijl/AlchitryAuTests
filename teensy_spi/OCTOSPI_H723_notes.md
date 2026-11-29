# Plan: octal SPI between a NUCLEO-H723ZG and the Alchitry Au V1

Status (2026-11-29): NUCLEO-H723ZG ordered from DigiKey, not arrived yet. Nothing
built so far. These notes are from a chat and were written from memory, not
checked against the datasheets: confirm the details marked (check) first.

## Why this board

- Goal: quad/octal SPI at 100 MHz or more, with the controller pins on headers.
- Teensy 4.x FlexIO can do quad or octal, but only about 30-60 MHz in spec
  (FlexIO clock about 120 MHz, divided by at least 2). On the T4.1 the only 8
  consecutive FlexIO pins are FlexIO3, which has no DMA. Quad with DMA is
  possible on FlexIO2 D0-D3 (pins 10, 12, 11, 13 (check)).
- Teensy 4.1 FlexSPI2 on the bottom QSPI pads is a real quad controller
  (48-54), but it's quad only and meant for PSRAM or flash.
- NUCLEO-H723ZG: STM32H723, Cortex-M7 at 550 MHz, 1 MB flash, **two OCTOSPI**
  on the morpho headers, onboard ST-LINK. About $30.
- Alternatives considered: NUCLEO-H7A3ZI-Q (2 MB flash, 280 MHz), H563ZI,
  U5A5ZJ-Q (4 MB), NUCLEO-H7S3L8 (600 MHz, XSPI, but only 64 KB flash, a
  two-project Boot + Appli setup and a separate XSPI I/O voltage). H743/H753
  only have QUADSPI.
- If 1 MB of flash runs out: put external flash on the second OCTOSPI and run
  code from it (memory-mapped).

## Things to check when the board arrives

- OCTOSPI pin options in the user manual (UM) and the morpho pin table. Some
  share pins with Ethernet RMII, USB or the ST-LINK UART, so you may need
  alternate pins or solder-bridge changes.
- The H723's highest OCTOSPI clock at 3.3 V (datasheet).
- Au side: all data lines, DQS and SCK must be in the **same I/O bank** as the
  clock-capable SCK pin (N11 = C45, IO_L13P_T2_MRCC_14, bank 14 (check)),
  because BUFIO only reaches its own bank. Check the Br/Au pin tables.
- Signals: 8 data, CLK, NCS, DQS, DRQ (to an EXTI interrupt pin) = 12 wires,
  plus several grounds.

## Changes from `sck_sv`

1. **Protocol is half-duplex.** OCTOSPI runs one direction per transaction,
   in phases: instruction, address, optional extra bytes, dummy cycles, data.
   Not full-duplex mode 1 like now.
   - SCK-domain command decoder, starting with two opcodes: write FIFO and
     read FIFO.
   - Data pins become `IOBUF`s. The FPGA drives them only in the data phase
     of a read. The dummy cycles give the bus time to change direction.
   - Keep DRQ as the request line.
2. **Output timing.** Today's MISO limit (about 79 MHz) comes from SCK pin ->
   BUFR -> flop -> `tx[~bit_ct]` mux -> route -> OBUF, about 9.7 ns. Octal SDR
   sends one byte per clock, so there's no bit-select mux:
   - put the I/O registers in the I/O cells (`IOB` = TRUE),
   - clock them through `BUFIO`, which is faster, and use BUFR for the fabric,
   - on the H723, use the OCTOSPI sample shift (`SSHIFT` (check): sample half
     a cycle later) together with the FPGA changing data on the falling edge,
     the same "full period" trick as now,
   - the H723 delay block (DLYB) can tune the sampling point,
   - later, in DTR mode: the FPGA drives DQS with its read data, so the round
     trip stops mattering (check DQS support in the H723 reference manual).
   - Throughput: 60 MHz octal SDR = 60 MB/s, compared with 7.5 MB/s today.
     100 MHz isn't needed to come out far ahead.
3. **Clock domain crossing.** The double transmit buffer relies on 8 SCK
   periods to refill one buffer. At one byte per clock that's gone:
   - widen to 32 bits in the SCK domain, then an async FIFO to the 100 MHz side,
   - SCK only runs during a transaction, so use the dummy cycles to pre-fetch
     the first read word. (`FRCK`, a free-running clock (check), is the
     alternative.)
4. **Testing.**
   - The OCTOSPI clock is its own clock source (for example a PLL output)
     divided by an integer prescaler, so you can test much finer steps than
     the Teensy's 120/80/60 MHz and find the real limit.
   - Adapt `timing.tcl` and the testbench: swap the mode 1 controller model
     for an OCTOSPI model (instruction, address, dummy, data phases).
   - Wiring: jumper wires are fine up to a few tens of MHz. Toward 60 MHz and
     above use a short ribbon cable with grounds between signals, and 22-33 Ω
     series resistors at the drivers.
   - Vivado ILA to watch the bus inside the FPGA.

## Bring-up order

1. Single-bit at about 10 MHz: write one register and read it back.
2. Quad, then octal, still on a slow clock.
3. Raise the clock in steps: 25, 50, 80, then 100 MHz and up.
4. Add DQS, then DTR.

## Next step

Draft the transaction format: opcodes, address width, dummy cycle count and
how DRQ is used. Then start an `ospi_sv` variant next to `sck_sv`, reusing
`fifo.sv`, `simple_dual_port_ram.sv`, the UART modules and the build, sim,
timing and flash scripts. On the MCU side: STM32CubeIDE, or STM32duino with
direct `HAL_OSPI_*` calls.
