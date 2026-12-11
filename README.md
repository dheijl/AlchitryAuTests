# AlchitryAuTests

 ## Some tests with the Alchitry Au FPGA kit

 - [io_add_decimal](https://github.com/dheijl/AlchitryAuTests/tree/main/io_add_decimal) : enter 2 4 digit numbers on the 7 segement display, add them using a bcd adder, and show the sum on the display.

 - [io_add_binary](https://github.com/dheijl/AlchitryAuTests/tree/main/io_add_binary) : enter 2 4 digit numbers on the 7 segement display, add them using a binary adder, and show the sum on the display.

 - [WIO-SPIO](https://github.com/dheijl/AlchitryAuTests/tree/main/WIO_SPIO) : proof of concept SPI communication between AU with Br and Seed WIO terminal, and also between the AU and a Teensy 4.1.

 - [echo_spi](https://github.com/dheijl/AlchitryAuTests/tree/main/echo_spi) : SPI speed test between the AU with Br and a Teensy 4.1. The Teensy sends SPI bursts with increasing frequency, and the AU echoes each byte as it is received. This goes on until what the receives no longer matches what it has sent.

 - [teensy_spi](https://github.com/dheijl/AlchitryAuTests/tree/main/teensy_spi): SPI speed tests between the AU with Br and a Teensy 4.1 ([Teensy_SPI](https://github.com/dheijl/Teensy_SPI) sketch). It contains several versions of the SPI peripheral:
   - the Lucid project in the folder itself: oversamples SCK with a 300 MHz Vivado clock wizard clock and uses a Vivado independent clock FIFO IP to buffer the SPI data and cross clock domains. Runs reliably at 38 MHz SPI speed.
   - [verilog](https://github.com/dheijl/AlchitryAuTests/tree/main/teensy_spi/verilog): the same oversampling design in plain Verilog, built with Vivado. `SPI_100MHz_notes.md` explains why it stops at about 40 MHz and what is needed to go faster.
   - [sck_verilog](https://github.com/dheijl/AlchitryAuTests/tree/main/teensy_spi/sck_verilog): Verilog version where the SPI peripheral is clocked directly by SCK, and the rest runs on the 100 MHz board clock, so no clock wizard or FIFO IP is needed. SCK moves to the clock-capable pin C45. Includes a simulation testbench and timing scripts.
   - [sck_sv](https://github.com/dheijl/AlchitryAuTests/tree/main/teensy_spi/sck_sv): the SystemVerilog version of sck_verilog, with build/sim/timing/flash scripts and a Python round-trip test (PC -> AU serial -> SPI -> Teensy -> AU -> PC). Tested reliable on hardware at 75 MHz SPI speed in both directions.

 - [nucleo_spi](https://github.com/dheijl/AlchitryAuTests/tree/main/nucleo_spi): the same SPI tests with a NUCLEO-H723ZG as SPI controller ([Nucleo_SPI](https://github.com/dheijl/Nucleo_SPI) firmware), whose SPI clock can be set to any whole MHz. [sck_sv](https://github.com/dheijl/AlchitryAuTests/tree/main/nucleo_spi/sck_sv) is the Teensy sck_sv design with the same Au pins. Tested reliable on hardware at 88 MHz SPI speed in both directions.

 - [nucleo_ospi](https://github.com/dheijl/AlchitryAuTests/tree/main/nucleo_ospi): octal SPI (1, 4 or 8 data lines) between the AU and the NUCLEO-H723ZG's OCTOSPI ([Nucleo_OSPI](https://github.com/dheijl/Nucleo_OSPI) firmware). The I/O registers sit in the AU's I/O cells and are clocked by BUFIO. Includes a full-design simulation testbench and timing scripts. Tested on hardware with random data (loopback test run by the Nucleo): 90-100 MHz on 8 lines (100 MB/s) is clean over 1,000,000 transfers; 110 MHz passes with ramp data but not quite with random data, and 60-85 MHz is worse than 90-100 MHz because of simultaneous switching on the jumper wires.

 - [nucleo_ospi_dtr](https://github.com/dheijl/AlchitryAuTests/tree/main/nucleo_ospi_dtr): the DTR version of nucleo_ospi (data on both clock edges, 2 bytes per cycle on 8 lines), with an optional DQS read strobe ([Nucleo_OSPI_DTR](https://github.com/dheijl/Nucleo_OSPI_DTR) firmware). Tested on hardware: with DQS, 80 MHz (160 MB/s) is the realistic limit for any data (1,000,000 random loopback transfers without an error), but only while the HAL's byte-by-byte FIFO access makes the clock stall between data cycles; with the Nucleo's faster 32-bit FIFO access (`u1`) reads still pass at 80 MHz, writes only up to 60 MHz, and with the Au's write calibration 80 MHz again in both directions. `u1` turned out not to keep the clock running either (reads stall a lot, writes a little); with MDMA (`u2`, 32-byte read requests, CPU-written head on writes) both directions run continuously up to 90 MHz, and the recommended 75/80/90 MHz settings pass 1,000,000 loop transfers each with it; recalibrated with `u2` (2026-12-09), 75/80/90 MHz each pass 20,000,000 loop transfers and 5,000,000 writes, with real margin at 80 MHz and almost none at 90, until GND wires twisted with IO0 and IO7 (2026-12-10) gave 90 MHz margin too (see the nucleo_ospi_dtr README, "Correction: `u1` stalls CLK too" and "MDMA reads with 32-byte requests"). 4096-byte PRBS transfers (2026-12-09): 0 errors in 3.2 million transfers at 80/90 MHz, and with MDMA the clock runs continuously over 4 KB (174 MB/s on the bus at 90 MHz with `u3`, the CPU staying off the bus; see "4096-byte transfers"). 90 MHz may or may not work depending on the wiring, and 100-110 MHz only works with friendly (ramp) data. Since 2026-12-11 it also does SDR data (Nucleo `s2`: with the sample shift), clean up to 140 MHz with a continuously running clock.

 - the other folders are just experiments to arrive at the above, like following the Lucid V2 tutorials.

### Surprise:
Contrary to what I would have expected, using the BCD adder is more resource efficient than using the binary adder, I assume the conversions BCD => binary => BCD are the cause of that:

-  **io_add_decimal**

```
---------------------------------------------------------------------------------
Detailed RTL Component Info : 
+---Adders : 
	   3 Input    5 Bit       Adders := 4     
	   2 Input    4 Bit       Adders := 6     
	   2 Input    2 Bit       Adders := 1     
+---Registers : 
	                4 Bit    Registers := 13    
	                2 Bit    Registers := 6     
	                1 Bit    Registers := 5     
+---Muxes : 
	   2 Input    4 Bit        Muxes := 7     
	   4 Input    4 Bit        Muxes := 2     
	   3 Input    4 Bit        Muxes := 12    
	   2 Input    2 Bit        Muxes := 1     
	   2 Input    1 Bit        Muxes := 10    
	   3 Input    1 Bit        Muxes := 1     
---------------------------------------------------------------------------------
Finished RTL Component Statistics 
---------------------------------------------------------------------------------
---------------------------------------------------------------------------------
Start Part Resource Summary
---------------------------------------------------------------------------------
Part Resources:
DSPs: 90 (col length:60)
BRAMs: 100 (col length: RAMB18 60 RAMB36 30)
---------------------------------------------------------------------------------

```
- **io_add_binary**

```
---------------------------------------------------------------------------------
Detailed RTL Component Info : 
+---Adders : 
	   3 Input   17 Bit       Adders := 4     
	   2 Input   15 Bit       Adders := 1     
	   3 Input   14 Bit       Adders := 4     
	   3 Input    9 Bit       Adders := 2     
	   2 Input    4 Bit       Adders := 2     
	   2 Input    2 Bit       Adders := 1     
+---Registers : 
	                4 Bit    Registers := 13    
	                2 Bit    Registers := 6     
	                1 Bit    Registers := 5     
+---Muxes : 
	   2 Input   17 Bit        Muxes := 4     
	   3 Input   15 Bit        Muxes := 1     
	   4 Input    4 Bit        Muxes := 2     
	   2 Input    4 Bit        Muxes := 3     
	   3 Input    4 Bit        Muxes := 12    
	   2 Input    2 Bit        Muxes := 1     
	   2 Input    1 Bit        Muxes := 10    
	   3 Input    1 Bit        Muxes := 1     
---------------------------------------------------------------------------------
Finished RTL Component Statistics 
---------------------------------------------------------------------------------
---------------------------------------------------------------------------------
Start Part Resource Summary
---------------------------------------------------------------------------------
Part Resources:
DSPs: 90 (col length:60)
BRAMs: 100 (col length: RAMB18 60 RAMB36 30)
---------------------------------------------------------------------------------

```

## Octal SPI with the NUCLEO-H723ZG: where it ended up (2026-12-11)

Summary of [nucleo_ospi](https://github.com/dheijl/AlchitryAuTests/tree/main/nucleo_ospi) (SDR) and [nucleo_ospi_dtr](https://github.com/dheijl/AlchitryAuTests/tree/main/nucleo_ospi_dtr) (DTR) with the [Nucleo_OSPI](https://github.com/dheijl/Nucleo_OSPI) and [Nucleo_OSPI_DTR](https://github.com/dheijl/Nucleo_OSPI_DTR) firmware. The details, measurements and settings are in those READMEs.

- **SDR:** 100 MHz on 8 lines, clean (`s1 f100 l8 y80`), 100 MB/s with the SDR design and firmware; measured with the HAL's byte-by-byte FIFO access, which stalls the clock.
- **SDR in the DTR design** (2026-12-11): nucleo_ospi_dtr and Nucleo_OSPI_DTR now also do SDR data (the opcode selects it; Nucleo `s1`/`s2`), with MDMA (continuous clock), PRBS, status and `autocal.py --data sdr-shift`. With the Nucleo's sample shift (`s2`, delay block tap `k2`) it is clean up to 140 MHz, the OCTOSPI's SDR rating (140 MB/s on the bus; 100 and 140 MHz with full counts and every margin clean, 110-130 MHz with reduced counts). Without the sample shift (`s1`) nothing works at 80 MHz. DTR at 90 MHz still moves more data (180 MB/s).
- **DTR with DQS:**
  - 80 MHz runs with margin in both directions, 160 MB/s on the bus, at any transfer length up to 4 KB (autocal at 256 and at 4096 bytes gives the same settings).
  - 90 MHz (180 MB/s) has margin too since GND wires were twisted with IO0 and IO7 (2026-12-10): 19 clean `y` values and an 18-tap IO0 write window (both were 3 before), 20,000,000 loop transfers and 5,000,000 writes clean, all margins clean. 75 and 80 MHz, recalibrated on that wiring, gained as much (80 MHz: 54 clean `y` values); 100 MHz has no clean `y` at all. A further GND twist on IO5 (recalibrated 2026-12-10/11 at 75/80/90 MHz) widened the IO4 and IO5 write windows; reads stayed the same and IO1 is now the narrowest write line.
  - The clock runs continuously in both directions, using MDMA (`u3,b2,x32,a2`: 32-byte read requests, the CPU writes the head of each write and stays off the bus during the data phase).
- **Calibration:** `autocal.py` finds the read (`y`, the Nucleo's DQS delay) and write settings automatically, including per-line write deskew with the Au's input delays (`i`, `j`). It also harvests rare failing transfers and replays them, verifies the result with long random runs, and checks the margins.
- **Limits found:**
  - The wiring sets the speed limit: crosstalk, ground bounce (twisting GND with the worst lines helped), and one DQS delay for all lines with no per-line read deskew.
  - The STM32H72x supports DQS only on 8 lines (errata ES0491 2.8.8): `l1 q1` reads come back corrupted, by the OCTOSPI itself.
  - Neither the HAL's byte-by-byte FIFO access nor 32-bit CPU access keeps the clock running: it stalls between data cycles, which made the early DTR results look better than they were. Only MDMA keeps it running.
- **Code:** the firmware is split into `lib/ospi_host` (the OCTOSPI driver: HAL/CMSIS only, no printing), `lib/au_ospi` (the Au's protocol) and the test code. `loop_test.py` and `autocal.py` document every option at the top of the script and in `--help`. The Au's LEDs show the bus phases (command, address, read, write).

Left open (none of it needed):

1. `autocal.py --rates 75,90 --length 4096` on the current wiring.
2. ~~Using `lib/ospi_host` in the SDR firmware (Nucleo_OSPI).~~ Done differently: SDR is now part of nucleo_ospi_dtr / Nucleo_OSPI_DTR (2026-12-11).
3. Not pursued: memory-mapped mode (the OCTOSPI maps the Au into the address space). It suits devices that act as memory (code in flash, a RAM or framebuffer), not a link test: the bus speed is the same, MDMA in indirect mode already keeps CLK running, accesses would come as short bursts each with its own command, and the Au would need a real address phase plus the OCTOSPI's read-ahead and NCS timeout. Only worth it if the Au should act as memory for an application, which would be a new project.
