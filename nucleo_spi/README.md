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
   115200 baud. Send `f<MHz>` (e.g. `f75`) on its serial port to change SCK.
2. **`sck_sv_ospi`** (later): octal SPI over the H723's OCTOSPI, see
   [`../teensy_spi/OCTOSPI_H723_notes.md`](../teensy_spi/OCTOSPI_H723_notes.md).

## Wiring (sck_sv)

The Nucleo uses **SPI1** on the Arduino (Zio) header CN7, which ST labels
"SPI_A". CS and DRQ are plain GPIOs (software CS, DRQ is polled).

| Signal | Au Br pin | Nucleo pin | Zio name | CN7 pin | color    |
| ------ | --------- | ---------- | -------- | ------- | -------- |
| cs     | A2        | PD14       | D10      | 16      | (yellow) |
| sck    | C45       | PA5        | D13      | 10      | (orange) |
| miso   | A9        | PA6        | D12      | 12      | (red)    |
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
