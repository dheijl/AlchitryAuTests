set_property PACKAGE_PIN N14 [get_ports {clk}]
set_property IOSTANDARD LVCMOS33 [get_ports {clk}]
# clk => 100000000Hz
create_clock -period 10.0 -name clk_0 -waveform {0.000 5.0} [get_ports clk]

set_property PACKAGE_PIN P6 [get_ports {rst_n}]
set_property IOSTANDARD LVCMOS33 [get_ports {rst_n}]

set_property PACKAGE_PIN K13 [get_ports {led[0]}]
set_property PACKAGE_PIN K12 [get_ports {led[1]}]
set_property PACKAGE_PIN L14 [get_ports {led[2]}]
set_property PACKAGE_PIN L13 [get_ports {led[3]}]
set_property PACKAGE_PIN M16 [get_ports {led[4]}]
set_property PACKAGE_PIN M14 [get_ports {led[5]}]
set_property PACKAGE_PIN M12 [get_ports {led[6]}]
set_property PACKAGE_PIN N16 [get_ports {led[7]}]
set_property IOSTANDARD LVCMOS33 [get_ports {led[*]}]

set_property PACKAGE_PIN P15 [get_ports {usb_rx}]
set_property IOSTANDARD LVCMOS33 [get_ports {usb_rx}]

set_property PACKAGE_PIN P16 [get_ports {usb_tx}]
set_property IOSTANDARD LVCMOS33 [get_ports {usb_tx}]

# ------------------------------------------------------------ OCTOSPI pins
# All in bank 14 with CLK, because BUFIO only reaches its own bank. CLK, NCS
# and DRQ stay where sck, cs and drq were in sck_sv, and IO0/IO1 take the
# MOSI/MISO pins (in 1-line mode IO0 is the controller's output, IO1 its
# input). Wiring table: ../README.md.
#
#   signal  Br   FPGA  bank-14 function
#   CLK     C45  N11   IO_L13P_T2_MRCC_14 (clock-capable)
#   NCS     A2   T8    IO_L21N_T3_DQS_A06_D22_14
#   DRQ     A8   R8    IO_L20N_T3_A07_D23_14
#   IO0     A6   R5    IO_L23P_T3_A03_D19_14
#   IO1     A9   P8    IO_L20P_T3_A08_D24_14
#   IO2     A3   T7    IO_L21P_T3_DQS_14 (see below)
#   IO3     A5   T5    IO_L23N_T3_A02_D18_14
#   IO4     C42  N13   IO_L11P_T1_SRCC_14
#   IO5     C43  P13   IO_L11N_T1_SRCC_14
#   IO6     C48  P10   IO_L14P_T2_SRCC_14
#   IO7     C49  P11   IO_L14N_T2_SRCC_14
#   (DQS    C9   R10   IO_L17P_T2_A14_D30_14, reserved, not used yet)
#
# C46 (N12, the other half of the CLK pair) is left free.
# IO2 (T7) is the other half of NCS's pair L21: it coupled read-data glitches
# into NCS, which the NCS filter in ospi_peripheral.sv handles. At 100 MHz IO2
# was the only late read line. Moving it to A27 (M6, partner A28 unused) made
# that worse, so it is back on A3 (T7), with a new jumper wire (2026-12-04).
set_property PACKAGE_PIN N11 [get_ports {sck}]
set_property PACKAGE_PIN T8  [get_ports {ncs}]
set_property PACKAGE_PIN R8  [get_ports {drq}]
set_property PACKAGE_PIN R5  [get_ports {io[0]}]
set_property PACKAGE_PIN P8  [get_ports {io[1]}]
set_property PACKAGE_PIN T7  [get_ports {io[2]}]
set_property PACKAGE_PIN T5  [get_ports {io[3]}]
set_property PACKAGE_PIN N13 [get_ports {io[4]}]
set_property PACKAGE_PIN P13 [get_ports {io[5]}]
set_property PACKAGE_PIN P10 [get_ports {io[6]}]
set_property PACKAGE_PIN P11 [get_ports {io[7]}]
set_property IOSTANDARD LVCMOS33 [get_ports {sck ncs drq io[*]}]

# idle when the Nucleo isn't connected or not running: not selected, CLK low
set_property PULLUP   TRUE [get_ports {ncs}]
set_property PULLDOWN TRUE [get_ports {sck}]

# input, output and tristate registers in the I/O cells (clocked by BUFIO)
set_property IOB TRUE [get_ports {io[*]}]
# fast edges for the read data; add 22-33 ohm series resistors if it rings
set_property SLEW FAST [get_ports {io[*]}]
set_property DRIVE 16  [get_ports {io[*]}]

# ---------------------------------------------------------- OCTOSPI timing
# Constrained for CLK = 100 MHz. timing.tcl re-times the routed design at
# other rates.
create_clock -period 10.000 -name sck -waveform {0.000 5.000} [get_ports sck]

# Nucleo -> Au (instruction, write data): the Nucleo changes IO on the
# falling CLK edge, we sample on the rising edge, half a period later.
# -max: OCTOSPI output valid time (DS13313: 1 ns) + 1 ns wire.
set_input_delay -clock sck -clock_fall -max 2.0 [get_ports {io[*]}]
set_input_delay -clock sck -clock_fall -min 0.0 [get_ports {io[*]}]

# Au -> Nucleo (read data): launched on the falling edge. With the sample
# shift on (s1) the Nucleo samples on the next falling edge, a full period
# later; that's what these delays assume. Without it (s0) it samples on the
# rising edge, half a period later, so subtract half a period from the
# setup slack. -max = the Nucleo's input setup time (DS13313: 3.0 ns),
# -min = -(input hold time, 1.5 ns). Wire delays are not included (the
# CLK and data wires both add to the round trip).
set_output_delay -clock sck -clock_fall -max 3.0  [get_ports {io[*]}]
set_output_delay -clock sck -clock_fall -min -1.5 [get_ports {io[*]}]

# The tristate registers turn the pins on a cycle before the first read data
# (ospi_peripheral.sv) and off asynchronously with NCS, so the enable has two
# periods to reach the pins.
set_multicycle_path -setup 2 -from [get_cells {ospi/t_q_reg[*]}] -to [get_ports {io[*]}]
set_multicycle_path -hold  1 -from [get_cells {ospi/t_q_reg[*]}] -to [get_ports {io[*]}]

# NCS is asynchronous: it sets `fresh`, puts the IO pins in high impedance
# and is synchronised into clk_0. The protocol gives it plenty of margin.
set_false_path -from [get_ports ncs]
# ncs_hi (the NCS glitch filter) only changes while NCS itself keeps the
# preset where it is, or while CLK is stopped (ospi_peripheral.sv).
set_false_path -from [get_cells {ospi/ncs_hi_reg}]

# Buffers and status cross between sck and clk_0 without synchronisers;
# they are stable for microseconds around the moment they are used (see
# ospi_peripheral.sv). Only bound the routing delay.
set_max_delay -datapath_only -from [get_clocks sck]   -to [get_clocks clk_0] 10.0
set_max_delay -datapath_only -from [get_clocks clk_0] -to [get_clocks sck]   10.0

# LEDs and DRQ are slow outputs.
set_false_path -to [get_ports {led[*] drq}]
