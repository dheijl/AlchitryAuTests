# Working in this repo

## Reading files: be frugal
- Never read a file whole when you only need part of it. Grep first, then Read with offset/limit around the hits.
- Generated/large files: never read whole, only grep or read small ranges:
  - Vivado reports (`*.rpt`, e.g. `alchitry_top_timing_summary_routed.rpt`, 300-650 KB): grep for `WNS`, `TNS`, `WHS`, `Timing constraints are not met`, `VIOLATED`, or the specific net/clock name.
  - Vivado/build logs (`*.log`, `vivado.log`, `runme.log`): grep for `ERROR`, `CRITICAL WARNING`, `WARNING:`, or tail the last ~50 lines.
  - Test/calibration logs (e.g. `autocal*/autocal.log`): grep or tail; don't read whole.
  - Xilinx IP sources (`cores/`, `ip_user_files/`, `*.gen/`, e.g. `fifo_generator_*.v`): vendor code, don't read; only check port lists via grep if needed.
- Ignore `build/`, `vivado/*.runs/`, `*.gen/`, `*.cache/`, `ip_user_files/` when searching for source; the real sources are the `.luc`/`.v`/`.sv`/`.xdc` files outside those dirs.
- Don't re-read a file already read in this session unless it changed.
