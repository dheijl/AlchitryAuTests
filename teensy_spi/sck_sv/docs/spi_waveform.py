#!/usr/bin/env python3
"""Generate spi_waveform.svg: one SPI byte at 60 MHz SCK (mode 1) and how
the received byte crosses into the 100 MHz domain (spi_peripheral.sv /
spi_buffer.sv).  No dependencies; render to PNG with
    inkscape spi_waveform.svg -o spi_waveform.png -d 150
"""

# ------------------------------------------------------------------ timing
T_SCK = 1000.0 / 60.0          # 16.667 ns
T_CLK = 10.0                   # 100 MHz
CS_FALL = 10.0
R0 = 20.0                      # first rising SCK edge
CLK_PHASE = 7.0                # clk rises at 7 + 10n (SCK and clk are asynchronous)
T_END = 212.0

D_SDI = 1.0                    # Teensy: MOSI changes just after the rising edge
D_SDO = 9.7                    # SCK fall -> MISO at the pin (timing.md, pin to pin)
D_CS_SDO = 7.0                 # CS low -> MSB driven (OBUFT enable), approx.
D_INT = 4.0                    # SCK pin -> SCK-domain FF output (IBUF+BUFR ~3.3 + clk-to-q)
D_Q = 0.6                      # clk-to-q in the clk domain

rise = [R0 + k * T_SCK for k in range(12)]
fall = [r + T_SCK / 2 for r in rise]
clk_r = [CLK_PHASE + T_CLK * n for n in range(22)]

MOSI0 = 0xA5
MOSI1 = 0x3C
TXB0 = 0xC3                    # tx_buf0: sent first (rx_toggle = 0)
TXB1 = 0x96                    # tx_buf1: sent second


def bits(v):
    return [(v >> (7 - i)) & 1 for i in range(8)]


# --------------------------------------------------------------- geometry
X0, S = 215, 5.55              # x of t = 0, px per ns
ROW_H, AMP = 36, 20
W = int(X0 + T_END * S + 30)


def x(t):
    return X0 + t * S


out = []


def emit(s):
    out.append(s)


# ------------------------------------------------------------ primitives
SLOPE = 0.7                    # ns, drawn edge slope


def wave_bit(y, events, color="#1f4e8c"):
    """events: list of (t, v), v in 0/1/'z'/'x'; first event at t=0."""
    hi, lo, mid = y - AMP / 2, y + AMP / 2, y
    lvl = {0: lo, 1: hi, "z": mid}
    for i, (t0, v) in enumerate(events):
        t1 = events[i + 1][0] if i + 1 < len(events) else T_END
        if v == "x":
            emit(f'<rect x="{x(t0):.1f}" y="{hi}" width="{x(t1) - x(t0):.1f}" '
                 f'height="{AMP}" fill="url(#hatch)" stroke="none"/>')
            continue
        dash = ' stroke-dasharray="3,3"' if v == "z" else ""
        emit(f'<line x1="{x(t0) + (SLOPE * S if i else 0):.1f}" y1="{lvl[v]}" '
             f'x2="{x(t1):.1f}" y2="{lvl[v]}" stroke="{color}" stroke-width="2"{dash}/>')
        if i:
            pv = events[i - 1][1]
            if pv != "x" and pv != v:
                emit(f'<line x1="{x(t0):.1f}" y1="{lvl[pv]}" x2="{x(t0) + SLOPE * S:.1f}" '
                     f'y2="{lvl[v]}" stroke="{color}" stroke-width="2"/>')


def wave_bus(y, events, color="#1f4e8c", fill="#eef3fa", fs=11):
    """events: list of (t, label); label None = z, 'x' = don't care."""
    hi, lo = y - AMP / 2, y + AMP / 2
    e = SLOPE * S
    for i, (t0, lab) in enumerate(events):
        t1 = events[i + 1][0] if i + 1 < len(events) else T_END
        a, b = x(t0), x(t1)
        last = i + 1 == len(events)
        if lab is None:
            emit(f'<line x1="{a}" y1="{y}" x2="{b}" y2="{y}" stroke="{color}" '
                 f'stroke-width="2" stroke-dasharray="3,3"/>')
            continue
        bb = b if last else b
        pts = (f"{a:.1f},{y} {a + e:.1f},{hi} {bb - (0 if last else e):.1f},{hi} "
               f"{bb:.1f},{y} {bb - (0 if last else e):.1f},{lo} {a + e:.1f},{lo}")
        f = "url(#hatch)" if lab == "x" else fill
        emit(f'<polygon points="{pts}" fill="{f}" stroke="{color}" stroke-width="1.5"/>')
        if lab != "x" and b - a > 14:
            emit(f'<text x="{(a + b) / 2:.1f}" y="{y + 4}" text-anchor="middle" '
                 f'font-size="{fs}" fill="#123">{lab}</text>')


def label(y, name, sub=None):
    emit(f'<text x="{X0 - 12}" y="{y + 4}" text-anchor="end" font-weight="bold">{name}</text>')
    if sub:
        emit(f'<text x="{X0 - 12}" y="{y + 17}" text-anchor="end" font-size="10" fill="#666">{sub}</text>')


def vline(t, y0, y1, color, dash="2,3", w=1.2):
    emit(f'<line x1="{x(t):.1f}" y1="{y0}" x2="{x(t):.1f}" y2="{y1}" stroke="{color}" '
         f'stroke-width="{w}" stroke-dasharray="{dash}"/>')


def marker(t, y, n, color):
    emit(f'<circle cx="{x(t):.1f}" cy="{y}" r="9" fill="{color}"/>'
         f'<text x="{x(t):.1f}" y="{y + 4}" text-anchor="middle" font-size="11" '
         f'font-weight="bold" fill="#fff">{n}</text>')


SECTIONS = []


def section(y, text, color):  # drawn last, on top of the dotted lines
    SECTIONS.append(f'<rect x="10" y="{y - 15}" width="{W - 20}" height="22" fill="{color}"/>'
                    f'<text x="18" y="{y}" font-weight="bold" fill="#333">{text}</text>')


# --------------------------------------------------------------- signals
cs = [(0, 1), (CS_FALL, 0)]

sck = [(0, 0)]
for r, f in zip(rise, fall):
    sck += [(r, 1), (f, 0)]
sck = [e for e in sck if e[0] < T_END]

mosi_bits = bits(MOSI0) + bits(MOSI1)
sdi = [(0, "x")] + [(rise[k] + D_SDI, mosi_bits[k]) for k in range(len(rise))]

miso_bits = bits(TXB0) + bits(TXB1)
sdo = [(0, "z"), (CS_FALL + D_CS_SDO, miso_bits[0])]
sdo += [(fall[k] + D_SDO, miso_bits[k + 1]) for k in range(11) if fall[k] + D_SDO < T_END]


def merge(ev):  # drop events that do not change the level (no edge drawn)
    m = [ev[0]]
    for e in ev[1:]:
        if e[1] != m[-1][1]:
            m.append(e)
    return m


sdi, sdo = merge(sdi), merge(sdo)

# SCK domain (times are when the FF outputs change: SCK fall + D_INT)
bit_ct = [(0, "0")] + [(fall[k] + D_INT, str((k + 1) % 8)) for k in range(11)
                       if fall[k] + D_INT < T_END]
T_RX = fall[7] + D_INT                         # rx_byte / rx_toggle update
rx_byte = [(0, "previous byte"), (T_RX, f"8'h{MOSI0:02X}  (stable until SCK fall #16, ≈282 ns)")]
rx_toggle = [(0, 0), (T_RX, 1)]

# 100 MHz domain
first_after = lambda t: next(c for c in clk_r if c > t)
T_S0 = first_after(T_RX)                       # rx_sync[0] captures
T_S1 = T_S0 + T_CLK                            # rx_sync[1]
T_X = T_S1 + T_CLK                             # data_out <= rx_byte  (the crossing)

clk = [(0, 0)]
for c in clk_r:
    clk += [(c, 1), (c + T_CLK / 2, 0)]
clk = [e for e in clk if e[0] < T_END]

rx_sync0 = [(0, 0), (T_S0 + D_Q, 1)]
rx_sync1 = [(0, 0), (T_S1 + D_Q, 1)]
cur = [(0, 0), (T_X + D_Q, 1)]
rx_event = [(0, 0), (T_S1 + D_Q, 1), (T_X + D_Q, 0)]
data_rdy = [(0, 0), (T_X + D_Q, 1), (T_X + T_CLK + D_Q, 0)]
data_out = [(0, "8'hFF"), (T_X + D_Q, f"{MOSI0:02X}"), (T_X + T_CLK + D_Q, "8'hFF")]
tx_buf0 = [(0, f"8'h{TXB0:02X}  (being sent)"), (T_X + D_Q, "next byte from fifo_in")]

# ------------------------------------------------------------------ layout
BLUE, ORANGE, RED = "#2b6cb0", "#d9822b", "#c0392b"
y = 95
rows = {}


def row(key):
    global y
    rows[key] = y
    y += ROW_H


section(y - 8, "Pins  (Teensy = controller, Au = peripheral, SPI mode 1: CPOL = 0, CPHA = 1)", "#e2eaf4")
y += 22
for k in ("cs", "sck", "sdi", "sdo"):
    row(k)
Y_PIN_END = y - ROW_H / 2
section(y - 4, "SCK domain  (spi_peripheral.sv, clocked by sck_clk = SCK + ≈3.3 ns IBUF/BUFR)", "#e9f3e6")
y += 26
for k in ("bit_ct", "rx_byte", "rx_toggle"):
    row(k)
Y_SCK_END = y - ROW_H / 2
section(y - 4, "100 MHz domain  (spi_buffer.sv, clk)", "#fbefe0")
y += 26
for k in ("clk", "rx_sync0", "rx_sync1", "rx_event", "cur", "data_rdy", "data_out", "tx_buf0"):
    row(k)
Y_CLK_END = y - ROW_H / 2
Y_AXIS = y + 2

# code box
CODE = [
    (BLUE, "S", "every SCK fall (blue dotted): Au samples SDI, Teensy samples SDO; Au moves SDO on to the next bit",
     ["always_ff @(negedge sck) shift <= {shift[5:0], sdi};",
      "always_ff @(negedge sck or posedge cs) bit_ct <= cs ? '0 : bit_ct + 3'd1;",
      "assign sdo = cs ? 1'bz : tx[~bit_ct];   // new bit reaches the pin ≈9.7 ns later, sampled one full period later"]),
    ("#2f855a", "1", f"SCK fall #8 (t = {fall[7]:.0f} ns, FFs switch ≈{D_INT:.0f} ns later): byte assembled in the SCK domain",
     ["if (bit_ct == 3'd7) begin  rx_byte <= {shift, sdi};  rx_toggle <= ~rx_toggle;  end",
      "assign tx = rx_toggle ? tx_byte1 : tx_byte0;   // SDO switches to tx_buf1 at the same edge"]),
    (ORANGE, "2", f"clk ↑ t = {T_S0:.0f} ns: first synchroniser FF sees the toggle (may go metastable if it changed in its setup/hold window)",
     ["always_ff @(posedge clk) rx_sync <= {rx_sync[0], rx_toggle};   // rx_sync[0] = 1"]),
    (ORANGE, "3", f"clk ↑ t = {T_S1:.0f} ns: second FF, now a clean level → byte-complete event for one cycle",
     ["rx_sync <= {rx_sync[0], rx_toggle};   // rx_sync[1] = 1",
      "assign rx_event = rx_sync[1] != cur;  // = 1  (also rx_pending)"]),
    (RED, "4", f"clk ↑ t = {T_X:.0f} ns: THE CROSSING. rx_byte (multi-bit, not synchronised) is copied; it has been stable for {T_X - T_RX:.0f} ns",
     ["if (rx_event) begin  data_out <= rx_byte;  data_rdy <= 1'b1;  cur <= ~cur;  end",
      "if (load) tx_buf0 <= fifo_dout;   // refill the buffer just sent; next used at SCK fall #16 (≈278 ns)"]),
]
Y_CODE = Y_AXIS + 45
code_h = sum(18 + 15 * len(c[3]) + 8 for c in CODE) + 20
H = int(Y_CODE + code_h + 15)

# ------------------------------------------------------------------- draw
hdr = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" '
       f'font-family="DejaVu Sans, Helvetica, Arial, sans-serif" font-size="12">',
       '<defs><pattern id="hatch" width="6" height="6" patternUnits="userSpaceOnUse" '
       'patternTransform="rotate(45)"><rect width="6" height="6" fill="#eeeeee"/>'
       '<line x1="0" y1="0" x2="0" y2="6" stroke="#bbbbbb" stroke-width="2"/></pattern>'
       '<marker id="arr" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" '
       'orient="auto-start-reverse"><path d="M0,0 L10,5 L0,10 z" fill="#333"/></marker></defs>',
       f'<rect width="{W}" height="{H}" fill="#ffffff"/>']
out = hdr

emit(f'<text x="18" y="30" font-size="17" font-weight="bold">First byte of a transfer: SCK = 60 MHz '
     f'(16.67 ns), Au clk = 100 MHz (10 ns)</text>')
emit(f'<text x="18" y="50" fill="#555">MOSI = 0x{MOSI0:02X} → Au,  MISO = 0x{TXB0:02X} (tx_buf0) → Teensy.  '
     f'SCK and clk are asynchronous: the phase shown is one example, the crossing takes 2–3 clk cycles.</text>')
emit(f'<text x="18" y="68" fill="#555">Delays are approximate (from timing.md / timing.tcl, slow corner). '
     f'<tspan fill="{BLUE}" font-weight="bold">Blue dotted</tspan>: SCK fall = bit sampled.  '
     f'<tspan fill="{ORANGE}" font-weight="bold">Orange dotted</tspan>: clk edges that move the byte across.  '
     f'<tspan fill="{RED}" font-weight="bold">Red</tspan>: byte enters the 100 MHz domain.</text>')

# light grid every 10 ns
for t in range(0, int(T_END) + 1, 10):
    emit(f'<line x1="{x(t)}" y1="88" x2="{x(t)}" y2="{Y_AXIS}" stroke="#f0f0f0"/>')
    emit(f'<text x="{x(t)}" y="{Y_AXIS + 14}" text-anchor="middle" font-size="10" fill="#777">{t}</text>')
emit(f'<text x="{X0 - 12}" y="{Y_AXIS + 14}" text-anchor="end" font-size="10" fill="#777">t (ns)</text>')

# sample lines (SCK falls)
for k, f in enumerate(fall):
    if f > T_END:
        break
    vline(f, rows["sck"] - 16, Y_SCK_END, BLUE)
    bitno = 7 - (k % 8)
    emit(f'<text x="{x(f):.1f}" y="{rows["sck"] - 18}" text-anchor="middle" font-size="10" '
         f'fill="{BLUE}" font-weight="bold">b{bitno}</text>')
# byte boundary
emit(f'<text x="{(x(rise[0]) + x(fall[7])) / 2:.1f}" y="{rows["cs"] - 14}" text-anchor="middle" '
     f'font-size="11" fill="{BLUE}">byte 1: 8 SCK periods = 133 ns</text>')
emit(f'<text x="{x(T_END) - 2:.1f}" y="{rows["cs"] - 14}" text-anchor="end" '
     f'font-size="11" fill="{BLUE}">byte 2 …</text>')

# CDC lines
for t in (T_S0, T_S1):
    vline(t, rows["rx_toggle"] - 14, Y_CLK_END, ORANGE, "4,3", 1.5)
vline(T_X, rows["cs"] - 10, Y_CLK_END, RED, "6,3", 2.2)

# waveforms
label(rows["cs"], "CS", "active low")
wave_bit(rows["cs"], cs)
label(rows["sck"], "SCK", "60 MHz")
wave_bit(rows["sck"], sck)
label(rows["sdi"], "SDI (MOSI)", "Teensy → Au")
wave_bit(rows["sdi"], sdi)
label(rows["sdo"], "SDO (MISO)", "Au → Teensy")
wave_bit(rows["sdo"], sdo)

# bit labels on SDI / SDO
for k in range(len(rise)):
    t0 = rise[k] + D_SDI
    if t0 + 6 < T_END:
        emit(f'<text x="{x(t0) + 22:.1f}" y="{rows["sdi"] + 4}" font-size="9" fill="#888">'
             f'{7 - k % 8}</text>')
sdo_starts = [CS_FALL + D_CS_SDO] + [fall[k] + D_SDO for k in range(11)]
for k, t0 in enumerate(sdo_starts):
    if t0 + 6 < T_END:
        emit(f'<text x="{x(t0) + 22:.1f}" y="{rows["sdo"] + 4}" font-size="9" fill="#888">'
             f'{7 - k % 8}</text>')

label(rows["bit_ct"], "bit_ct", "async reset by CS")
wave_bus(rows["bit_ct"], bit_ct, "#2f855a", "#eef7ec")
label(rows["rx_byte"], "rx_byte")
wave_bus(rows["rx_byte"], rx_byte, "#2f855a", "#eef7ec")
label(rows["rx_toggle"], "rx_toggle")
wave_bit(rows["rx_toggle"], rx_toggle, "#2f855a")

label(rows["clk"], "clk", "100 MHz")
wave_bit(rows["clk"], clk, "#8a5a00")
label(rows["rx_sync0"], "rx_sync[0]", "ASYNC_REG")
wave_bit(rows["rx_sync0"], rx_sync0, "#8a5a00")
label(rows["rx_sync1"], "rx_sync[1]", "ASYNC_REG")
wave_bit(rows["rx_sync1"], rx_sync1, "#8a5a00")
label(rows["rx_event"], "rx_event", "rx_sync[1] != cur")
wave_bit(rows["rx_event"], rx_event, "#8a5a00")
label(rows["cur"], "cur")
wave_bit(rows["cur"], cur, "#8a5a00")
label(rows["data_rdy"], "data_rdy")
wave_bit(rows["data_rdy"], data_rdy, "#8a5a00")
label(rows["data_out"], "data_out")
wave_bus(rows["data_out"], data_out, "#8a5a00", "#fbf1e4")
label(rows["tx_buf0"], "tx_buf0")
wave_bus(rows["tx_buf0"], tx_buf0, "#8a5a00", "#fbf1e4")

# delay annotations
ya = rows["sdo"] - AMP / 2 - 5
emit(f'<line x1="{x(fall[0]):.1f}" y1="{ya}" x2="{x(fall[0] + D_SDO):.1f}" y2="{ya}" stroke="#333" '
     f'marker-end="url(#arr)"/>')
emit(f'<text x="{x(fall[0]) + 2:.1f}" y="{ya - 3}" font-size="9" fill="#333">≈9.7 ns</text>')
ya = rows["bit_ct"] - AMP / 2 - 4
emit(f'<line x1="{x(fall[0]):.1f}" y1="{ya}" x2="{x(fall[0] + D_INT):.1f}" y2="{ya}" stroke="#333" '
     f'marker-end="url(#arr)"/>')
# rx_toggle -> rx_sync[0]
emit(f'<path d="M{x(T_RX):.1f},{rows["rx_toggle"] - AMP / 2} C{x(T_RX) + 10:.1f},{rows["rx_toggle"] + 20} '
     f'{x(T_S0) - 10:.1f},{rows["rx_sync0"] - 30} {x(T_S0 + D_Q):.1f},{rows["rx_sync0"] - AMP / 2 - 2}" '
     f'fill="none" stroke="{ORANGE}" stroke-width="1.3" marker-end="url(#arr)"/>')
# rx_byte -> data_out
emit(f'<path d="M{x(T_X - 3):.1f},{rows["rx_byte"] + AMP / 2 + 2} L{x(T_X - 3):.1f},{rows["data_out"] - AMP / 2 - 3}" '
     f'fill="none" stroke="{RED}" stroke-width="1.3" marker-end="url(#arr)"/>')
# latency bracket
yb = rows["cur"] - 2
emit(f'<line x1="{x(T_RX):.1f}" y1="{yb}" x2="{x(T_X):.1f}" y2="{yb}" stroke="#555" '
     f'marker-start="url(#arr)" marker-end="url(#arr)"/>')
emit(f'<text x="{(x(T_RX) + x(T_X)) / 2:.1f}" y="{yb - 4}" text-anchor="middle" font-size="10" '
     f'fill="#555">{T_X - T_RX:.0f} ns</text>')

emit(f'<text x="{x(fall[0] + D_INT) + 3:.1f}" y="{ya + 3}" font-size="9" fill="#333">≈4 ns</text>')
for sec in SECTIONS:
    emit(sec)

# numbered markers
marker(fall[7] + D_INT, rows["rx_byte"] - AMP / 2 - 10, "1", "#2f855a")
marker(T_S0, rows["clk"] - AMP / 2 - 9, "2", ORANGE)
marker(T_S1, rows["clk"] - AMP / 2 - 9, "3", ORANGE)
marker(T_X, rows["cs"] - 22, "4", RED)
emit(f'<text x="{x(T_X) - 13:.1f}" y="{rows["cs"] - 18}" text-anchor="end" font-size="11" font-weight="bold" '
     f'fill="{RED}">byte crosses: data_out &lt;= rx_byte</text>')

# code box
emit(f'<rect x="12" y="{Y_CODE - 22}" width="{W - 24}" height="{code_h}" rx="6" fill="#fafafa" stroke="#ccc"/>')
emit(f'<text x="24" y="{Y_CODE - 4}" font-weight="bold">Corresponding SystemVerilog '
     f'(spi_peripheral.sv / spi_buffer.sv)</text>')
yc = Y_CODE + 20
for color, n, title, lines in CODE:
    emit(f'<circle cx="34" cy="{yc - 4}" r="9" fill="{color}"/><text x="34" y="{yc}" text-anchor="middle" '
         f'font-size="11" font-weight="bold" fill="#fff">{n}</text>')
    emit(f'<text x="52" y="{yc}" font-weight="bold" fill="#222">{title}</text>')
    yc += 16
    for ln in lines:
        ln = ln.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
        emit(f'<text x="64" y="{yc}" font-family="DejaVu Sans Mono, monospace" font-size="11.5" '
             f'fill="#333" xml:space="preserve">{ln}</text>')
        yc += 15
    yc += 10

emit("</svg>")

if __name__ == "__main__":
    import pathlib
    p = pathlib.Path(__file__).with_suffix(".svg")
    p.write_text("\n".join(out) + "\n", encoding="utf-8")
    print(f"wrote {p}  ({W}x{H})  rx flip {T_RX:.1f}  sync0 {T_S0}  sync1 {T_S1}  crossing {T_X}")
