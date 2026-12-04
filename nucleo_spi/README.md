# SPI between the Au and a NUCLEO-H723ZG

The Teensy 4.1 in [`../teensy_spi`](../teensy_spi) tops out at 60 MHz SCK, partly
because it can only make 120/80/60/48... MHz. The NUCLEO-H723ZG (STM32H723,
550 MHz Cortex-M7) replaces it as the SPI controller.

Plan:

1. **`sck_sv`**: a copy of [`../teensy_spi/sck_sv`](../teensy_spi/sck_sv) with
   the same FPGA design and Au pins. Only the controller changes. Changes from
   the original: the Vivado project is called `nucleo_spi`, and
   `serial_test.py` takes `--nucleo PORT|auto` (the ST-LINK virtual COM port)
   instead of `--teensy`. Build, sim, timing and flash work as described in
   the [original README](../teensy_spi/sck_sv/README.md). The Nucleo firmware
   is the Nucleo_SPI PlatformIO project (next to Teensy_SPI). It does what
   Teensy_SPI does: SPI mode 1, wait for DRQ, one 196-byte transfer sending
   the "quick brown fox" text, and print `TX: <hex>` / `RX: <hex>` lines at
   115200 baud. Send `f<MHz>` (e.g. `f75`) on its serial port to change SCK,
   or let `serial_test.py -i 75` do it before the test.
2. **Octal SPI** over the H723's OCTOSPI: moved to
   [`../nucleo_ospi`](../nucleo_ospi) (plan in
   [`../teensy_spi/OCTOSPI_H723_notes.md`](../teensy_spi/OCTOSPI_H723_notes.md)).

## Wiring (sck_sv)

The Nucleo uses **SPI1** on the Arduino (Zio) header CN7, which ST labels
"SPI_A". CS and DRQ are plain GPIOs (software CS, DRQ is polled).

| Signal | Au Br pin | Nucleo pin | Zio name | CN7 pin | color    |
| ------ | --------- | ---------- | -------- | ------- | -------- |
| cs     | A2        | PD14       | D10      | 16      | (yellow) |
| sck    | C45       | PA5        | D13      | 10      | (orange) |
| miso   | A9        | PA6        | D12      | 12      | (purple) |
| mosi   | A6        | PB5        | D11      | 14      | (brown)  |
| drq    | A8        | PD15       | D9       | 18      | (black)  |
| GND    | GND       | GND        |          | 8       | (green)  |

- SPI1 pins are AF5: PA5 = SPI1_SCK, PA6 = SPI1_MISO, PB5 = SPI1_MOSI.
- D11 is PB5 with the default solder bridges (SB35 on, SB33 off). PA7 is
  used by Ethernet.
- The CN7 pin numbers are verified against UM2407, see Nucleo-CN.png.
- Both boards use 3.3 V I/O.

## SCK rate

H7 SPI divides its kernel clock by a power of two (2..256). The kernel clock
can come from a PLL output (PLL1Q, PLL2P or PLL3P), so rates like 64, 70 or
75 MHz are possible by changing the PLL instead of the divider. That makes it
possible to find where between 60 and 80 MHz the MISO limit really is. Check
the H723 datasheet for the highest SPI1 SCK the chip supports.

## Hardware test results (sck_sv)

Au with the Nucleo running Nucleo_SPI, jumper wires between the boards,
`serial_test.py --nucleo auto` (echo, MOSI and MISO checked) with the default
64-byte lines, SCK set with the `f<MHz>` command:

| SCK    | Test                   | Result                                                                  |
| ------ | ---------------------- | ----------------------------------------------------------------------- |
| 80 MHz | `-n 256`               | 256/256 OK                                                              |
| 88 MHz | `-n 256`               | 256/256 OK                                                              |
| 88 MHz | `-n 1000`              | 1000/1000 OK                                                            |
| 88 MHz | `-n 1000 --length 192` | 1000/1000 OK                                                            |
| 89 MHz | `-n 256`               | 252/256 OK, 4 MISO errors                                               |
| 90 MHz | `-n 256`               | every line fails on MISO, at a different byte each time (20, 28, 50...) |

Every transfer is 196 bytes. With 64-byte lines, MISO carries the line in
the first 64 bytes and 0xFF filler after that. `--length 196` would put test
data in every MISO byte.

**88 MHz is the highest working rate**, against 60 MHz with the Teensy (80 MHz
failed there). It's also above the ~79 MHz MISO limit from the slow-corner
timing analysis, which is worst case; a board at room temperature is faster.

The 4 errors at 89 MHz all have the same shape: bit 0 read as 1 instead of 0
(`2b` for `2a`, `6b` for `6a`). In both bytes bit 1 is 1, so the Nucleo
sampled bit 0 while MISO still had bit 1 on it. MISO is just too late. Both
bytes end in the alternating pattern `...101010`, the fastest toggling on
MISO, so the wiring probably makes the slowest edges worse.

At 90 MHz it's MISO that fails, as the timing analysis predicts, and MOSI
still works. The failures come at a different byte on each line rather than
from the first byte. That means MISO arrives right at the edge of the
Nucleo's sampling window, so bits are only sometimes too late. It doesn't
look like a wiring or protocol fault.
