# Timing reports for the routed design. Run after build.tcl, from this directory:
#   vivado -mode batch -nojournal -nolog -source timing.tcl
#
# Writes to vivado/:
#   timing_summary.rpt      full summary with the constraints in alchitry.xdc
#   timing_ospi_<MHz>.rpt   IO in/out, sck-internal and sck<->clk_0 paths
# and prints:
#   - a slack table per CLK rate (write inputs, sck-internal, clk_0),
#   - the read outputs' clock-to-out times (pin CLK -> pin IO/DQS), and from
#     those the Nucleo delay block window without DQS (q0) and the DQS-to-data
#     skew (q1). See the read data comments in constraint/alchitry.xdc.
# The design is placed and routed once (for the period in alchitry.xdc);
# other rates only re-time that same routing.

set rates {50 75 100 110 125 140}

open_project ./vivado/nucleo_ospi_dtr.xpr
open_run impl_1

report_timing_summary -max_paths 10 -file ./vivado/timing_summary.rpt

proc worst {args} {
    set p [get_timing_paths {*}$args -max_paths 1 -nworst 1]
    if {[llength $p] == 0} { return "" }
    return [get_property SLACK $p]
}

set io  [get_ports {io[*]}]
set out [get_ports {io[*] dqs}]
set table {}
foreach mhz $rates {
    set per  [format %.3f [expr {1000.0 / $mhz}]]
    set half [format %.3f [expr {$per / 2.0}]]
    # same name, so the constraints in alchitry.xdc stay attached
    create_clock -period $per -name sck -waveform [list 0.000 $half] [get_ports sck]
    # write data: valid T/4 + 1.25 ns (+0.5 ns wire skew) after each edge,
    # held T/4 (-0.5 ns), written edge to same edge as in alchitry.xdc
    set dmax [expr {3.0 * $per / 4.0 + 1.75}]
    set dmin [expr {$per / 4.0 - 0.5}]
    set_input_delay -clock sck -max $dmax $io
    set_input_delay -clock sck -min $dmin $io
    set_input_delay -clock sck -clock_fall -max $dmax $io -add_delay
    set_input_delay -clock sck -clock_fall -min $dmin $io -add_delay

    set f ./vivado/timing_ospi_${mhz}.rpt
    report_timing -from $io  -delay_type min_max -max_paths 4 -file $f
    report_timing -to   $out -delay_type min_max -max_paths 4 -file $f -append
    report_timing -from [get_clocks sck]   -to [get_clocks sck]   -max_paths 8 -file $f -append
    report_timing -from [get_clocks sck]   -to [get_clocks clk_0] -max_paths 4 -file $f -append
    report_timing -from [get_clocks clk_0] -to [get_clocks sck]   -max_paths 4 -file $f -append

    lappend table [list $mhz \
        [worst -from $io -setup] [worst -from $io -hold] \
        [worst -from [all_registers -clock sck] -to [all_registers -clock sck] -setup] \
        [worst -from [get_clocks clk_0] -to [get_clocks clk_0] -setup]]
}

# Clock-to-out per output pin, from the frame in alchitry.xdc (each edge to
# the same edge a period later, output delays 0): max = period - setup slack
# (slow corner), min = hold slack (fast corner). The same at every rate.
# Data paths only: the tristate enable has its own multicycle path.
set per [expr {1000.0 / [lindex $rates 0]}]
create_clock -period $per -name sck -waveform [list 0.000 [expr {$per / 2.0}]] [get_ports sck]
set tco {}
foreach p [lsort -dictionary $out] {
    set pin [get_ports $p]
    set su [get_timing_paths -to $pin -setup -max_paths 1 -nworst 1 \
                -from [get_cells -hier -filter {REF_NAME == ODDR}]]
    set ho [get_timing_paths -to $pin -hold  -max_paths 1 -nworst 1 \
                -from [get_cells -hier -filter {REF_NAME == ODDR}]]
    lappend tco [list $p [expr {$per - [get_property SLACK $su]}] [get_property SLACK $ho]]
}

# in a proc so batch mode doesn't echo every line
proc print_results {table tco} {
puts ""
puts "Worst slack (ns), negative = fails."
puts [format "%-8s %10s %10s %10s %10s" CLK write_su write_hold sck_int clk_0]
foreach row $table {
    lassign $row mhz a b e g
    puts [format "%-8s %10s %10s %10s %10s" "${mhz}MHz" $a $b $e $g]
}

puts ""
puts "Read outputs, clock-to-out (pin CLK -> pin) in ns:"
puts [format "%-8s %8s %8s" pin max min]
set dmax -1e9; set dmin 1e9; set dmaxlo 1e9
foreach row $tco {
    lassign $row p mx mn
    puts [format "%-8s %8.2f %8.2f" $p $mx $mn]
    if {$p eq "dqs"} {
        set qmax $mx; set qmin $mn
    } else {
        set dmax [expr {max($dmax, $mx)}]
        set dmaxlo [expr {min($dmaxlo, $mx)}]
        set dmin [expr {min($dmin, $mn)}]
    }
}
puts [format "Data lines: %.2f..%.2f ns (slow-corner spread between lines %.2f ns)" \
    $dmin $dmax [expr {$dmax - $dmaxlo}]]

puts ""
puts "q1 (DQS): data vs DQS at the Au's pins, slow corner: up to [format %.2f [expr {$dmax - $qmax}]] ns later,"
puts "  [format %.2f [expr {$qmax - $dmaxlo}]] ns earlier (DS13313 allows +-1 ns at the Nucleo, wires included)."

puts ""
puts "q0 (no DQS): the Nucleo samples half a period after each launch edge plus"
puts "its delay block D. It needs the data 3.0 ns before and 1.5 ns after that,"
puts "so D must be >= tco_max + 3.0 - T/2 and <= tco_min - 1.5, both plus the"
puts "wire round trip (CLK there, data back). Across corners:"
puts [format "%-8s %10s %10s" CLK D_min D_max]
foreach row $table {
    set mhz [lindex $row 0]
    set half [expr {500.0 / $mhz}]
    puts [format "%-8s %10.2f %10.2f" "${mhz}MHz" [expr {$dmax + 3.0 - $half}] [expr {$dmin - 1.5}]]
}
puts "D_min > D_max: no delay works in every corner; on one board at one"
puts "temperature the window is much wider than that, so y<n>/k<n> are tuned on"
puts "the hardware, as for SDR."
}
print_results $table $tco
