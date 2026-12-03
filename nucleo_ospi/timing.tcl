# Timing reports for the routed design. Run after build.tcl, from this directory:
#   vivado -mode batch -nojournal -nolog -source timing.tcl
#
# Writes to vivado/:
#   timing_summary.rpt      full summary with the constraints in alchitry.xdc
#   timing_ospi_<MHz>.rpt   IO in/out, sck-internal and sck<->clk_0 paths
# and prints a slack table. The design is placed and routed once (for the
# period in alchitry.xdc); other rates only re-time that same routing.

set rates {50 75 100 125 140}

open_project ./vivado/nucleo_ospi.xpr
open_run impl_1

report_timing_summary -max_paths 10 -file ./vivado/timing_summary.rpt

proc worst {args} {
    set p [get_timing_paths {*}$args -max_paths 1 -nworst 1]
    if {[llength $p] == 0} { return "" }
    return [get_property SLACK $p]
}

set io [get_ports {io[*]}]
set table {}
foreach mhz $rates {
    set per  [format %.3f [expr {1000.0 / $mhz}]]
    set half [format %.3f [expr {$per / 2.0}]]
    # same name, so the I/O delays in alchitry.xdc follow the new period
    create_clock -period $per -name sck -waveform [list 0.000 $half] [get_ports sck]

    set f ./vivado/timing_ospi_${mhz}.rpt
    report_timing -from $io -delay_type min_max -max_paths 4 -file $f
    report_timing -to   $io -delay_type min_max -max_paths 4 -file $f -append
    report_timing -from [get_clocks sck]   -to [get_clocks sck]   -max_paths 8 -file $f -append
    report_timing -from [get_clocks sck]   -to [get_clocks clk_0] -max_paths 4 -file $f -append
    report_timing -from [get_clocks clk_0] -to [get_clocks sck]   -max_paths 4 -file $f -append

    lappend table [list $mhz \
        [worst -from $io -setup] [worst -from $io -hold] \
        [worst -to $io -setup]   [worst -to $io -hold] \
        [worst -from [all_registers -clock sck] -to [all_registers -clock sck] -setup] \
        [worst -from [get_clocks clk_0] -to [get_clocks clk_0] -setup]]
}

# in a proc so batch mode doesn't echo every line
proc print_results {table} {
puts ""
puts "Worst slack (ns), negative = fails. read_* assume the Nucleo's sample shift (s1)."
puts [format "%-8s %10s %10s %10s %10s %10s %10s" CLK write_su write_hold read_su read_hold sck_int clk_0]
foreach row $table {
    lassign $row mhz a b c d e g
    puts [format "%-8s %10s %10s %10s %10s %10s %10s" "${mhz}MHz" $a $b $c $d $e $g]
}
lassign [lindex $table 0] mhz a b c
set per [expr {1000.0 / $mhz}]
# read data: launched on a falling edge, sampled a full period later (s1) or
# half a period later (s0); per - slack is the time it actually needs
set need [expr {$per - $c}]
puts [format "Read data needs %.2f ns (with the 3 ns setup in alchitry.xdc): CLK up to about %.1f MHz with s1, %.1f MHz with s0" \
    $need [expr {1000.0 / $need}] [expr {500.0 / $need}]]
# write data: launched on a falling edge, sampled half a period later
set need [expr {$per / 2.0 - $a}]
puts [format "Write data needs %.2f ns (with the 2 ns input delay): CLK up to about %.1f MHz" \
    $need [expr {500.0 / $need}]]
}
print_results $table
