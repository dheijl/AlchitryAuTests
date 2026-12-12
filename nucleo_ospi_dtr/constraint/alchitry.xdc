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
#   DQS     C9   R10   IO_L17P_T2_A14_D30_14 (partner T10 = A49, unused)
#
# The same pins as ../nucleo_ospi, plus DQS.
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
set_property PACKAGE_PIN R10 [get_ports {dqs}]
set_property IOSTANDARD LVCMOS33 [get_ports {sck ncs drq io[*] dqs}]

# idle when the Nucleo isn't connected or not running: not selected, CLK low
set_property PULLUP   TRUE [get_ports {ncs}]
set_property PULLDOWN TRUE [get_ports {sck}]

# tristate registers in the I/O cells with the IDDR/ODDR (clocked by BUFIO)
set_property IOB TRUE [get_ports {io[*] dqs}]
# Read data edges. Was SLEW FAST + DRIVE 16: at 100 MHz the 0x0a -> 0xff
# transition (6 lines rising together) read the two lines that stay high as
# 0 (F7/FD): switching noise. DRIVE 8 improved it (23..80/100 instead of
# ~0); now trying SLEW SLOW too (clock-to-out +0.8 ns, so the y window moves).
# Next option: 22-33 ohm series resistors.
# DRIVE 4 was tried (2026-12-05): with random data at 80 MHz it cured a line
# staying low reading 1 when 6-7 other lines fell at once (ground bounce),
# but single-transfer low pulses then read as 1 (edges too slow), several
# bytes per line: worse. So DRIVE 8.
set_property SLEW SLOW [get_ports {io[*] dqs}]
set_property DRIVE 8   [get_ports {io[*] dqs}]

# ---------------------------------------------------------- OCTOSPI timing
# Constrained for CLK = 100 MHz. timing.tcl re-times the routed design at
# other rates (and recomputes the write input delays, which depend on the
# period).
create_clock -period 10.000 -name sck -waveform {0.000 5.000} [get_ports sck]

# Nucleo -> Au (instruction, write data). DTR with DHQC: the Nucleo changes
# IO a quarter period after each CLK edge, and the Au samples on the next
# edge. DS13313 Table 77 (DHQC = 1): valid at most T/4 + 1.25 ns, held at
# least T/4. Plus +-0.5 ns of wire skew between CLK and data.
# Vivado pairs these delays edge to same edge (a rise-referenced delay is
# checked against rising captures), so they are written that way:
#  - setup: data sampled on a rising edge went out T/4 after the falling edge
#    before it, i.e. 3T/4 after the rising edge before that:
#    -max = 3T/4 + 1.25 + 0.5 = 9.25 at 100 MHz,
#  - hold: data going out T/4 after an edge must not disturb the sample on
#    that edge: -min = T/4 - 0.5 = 2.0.
# The same for falling-edge samples. The instruction is SDR (changes only
# after falling edges), which this covers. The IDELAYs on the inputs
# (ospi_peripheral.sv) make up for the CLK pin -> BUFIO delay, without them
# the hold check fails above ~90 MHz.
set_input_delay -clock sck -max 9.25 [get_ports {io[*]}]
set_input_delay -clock sck -min 2.0  [get_ports {io[*]}]
set_input_delay -clock sck -clock_fall -max 9.25 [get_ports {io[*]}] -add_delay
set_input_delay -clock sck -clock_fall -min 2.0  [get_ports {io[*]}] -add_delay

# Au -> Nucleo (read data, DQS). The ODDRs send the first transfer of a cycle
# from a falling edge and the second from the next rising edge. Each transfer
# is on the pins for only half a period.
#  - Without DQS (q0) the Nucleo samples half a period after each launch
#    edge, plus its delay block (y<n>, k<n>). The delay that works depends on
#    the Au's clock-to-out time, which varies by several ns between the slow
#    and fast corners, while each transfer is only half a period long and the
#    Nucleo asks 3.0 + 1.5 ns setup + hold (DS13313). That can't be met for
#    all corners at once; the delay is tuned on the board instead, as y<n> was
#    for SDR.
#  - With DQS (q1) what counts is the skew between DQS and the data at the
#    Nucleo (DS13313 Table 78: at most +-1 ns, wires included).
# So these output delays don't model the Nucleo. They only frame the paths
# (pin CLK -> pin IO/DQS, each edge to the same edge a period later, always
# met below ~130 MHz) so that timing.tcl can read the clock-to-out times from
# the slacks: max = period - setup slack, min = hold slack. From those it
# prints the delay-block window for q0 and the DQS-to-data skew for q1.
set_output_delay -clock sck -clock_fall -max 0.0 [get_ports {io[*] dqs}]
set_output_delay -clock sck -clock_fall -min 0.0 [get_ports {io[*] dqs}]
set_output_delay -clock sck -max 0.0 [get_ports {io[*] dqs}] -add_delay
set_output_delay -clock sck -min 0.0 [get_ports {io[*] dqs}] -add_delay
# only edge to same edge, see above
set_false_path -rise_from [get_clocks sck] -through [get_ports {io[*] dqs}] -fall_to [get_clocks sck]
set_false_path -fall_from [get_clocks sck] -through [get_ports {io[*] dqs}] -rise_to [get_clocks sck]

# The tristate registers turn the pins on a cycle before the first read data
# (ospi_peripheral.sv) and off asynchronously with NCS, so the enable has two
# periods to reach the pins.
set_multicycle_path -setup 2 -from [get_cells {ospi/t_q_reg[*] ospi/dqs_t_reg}] -to [get_ports {io[*] dqs}]
set_multicycle_path -hold  1 -from [get_cells {ospi/t_q_reg[*] ospi/dqs_t_reg}] -to [get_ports {io[*] dqs}]

# NCS is asynchronous: it sets `fresh`, puts the IO pins in high impedance
# and is synchronised into clk_0. The protocol gives it plenty of margin.
# Assumption (not timed, because of these false paths): NCS falling releases
# the asynchronous set of `fresh`, t_q, dqs_t and the ODDRs (ncs_end), and
# that release must meet the recovery time before f_0, the first falling
# CLK edge that uses `fresh`. f_0 is at least half a CLK period after c_0,
# which follows NCS low, so a controller that starts CLK after NCS is low
# (as the OCTOSPI does) always meets it. NCS rising (ncs_end set) only
# happens with CLK stopped.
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
