// OCTOSPI peripheral for the NUCLEO-H723ZG (Nucleo_OSPI_DTR firmware):
// SDR instruction, DTR (double transfer rate) data, clock mode 0 (CLK low
// while NCS is high). The SDR version is ../../nucleo_ospi.
//
// Transaction format (see ../README.md):
//
//   instruction  8 cycles, SDR, always 1 line (IO0), MSB first: the opcode
//   dummy        DUMMY cycles, reads only (bus turnaround + prefetch)
//   data         DTR: a transfer on each CLK edge, on 1, 4 or 8 lines, MSB
//                first. Per cycle: 8 lines 2 bytes, 4 lines 1 byte (high
//                nibble on the rising edge), 1 line 2 bits
//
//   opcode  meaning                        lines (instruction-address-data)
//   0x0E    write (controller -> Au)       1-0-1D
//   0x0D    read  (Au -> controller)       1-0-1D, data on IO1
//   0x3E    write                          1-0-4D
//   0x6D    read                           1-0-4D
//   0x8E    write                          1-0-8D
//   0x8D    read                           1-0-8D
//
//   loopback (Nucleo_OSPI_DTR's r<n> test), opcode + 0x10:
//   0x1E    loop write                     1-0-1D
//   0x1D    loop read                      1-0-1D, data on IO1
//   0x4E    loop write                     1-0-4D
//   0x7D    loop read                      1-0-4D
//   0x9E    loop write                     1-0-8D
//   0x9D    loop read                      1-0-8D
//
// These are made-up opcodes (only 0x0D is a flash DTR read), different from
// the SDR ones so that an SDR controller gets no answer instead of garbage.
// Any other opcode is ignored (the Au never drives the bus and the data is
// discarded).
//
// A loop write stores its data in the receive buffer like a write, but sets
// neither last_wr nor last_rd, so the system side doesn't echo it to the
// serial port (which would take 2.6 ms for 256 bytes at 1 Mbaud). A loop
// read returns the receive buffer from address 0, i.e. what the last write
// stored, with no 0xFF filler (beyond 256 bytes it wraps around).
//
// Writes: the controller must send one more CLK cycle than the data needs
// (Nucleo_OSPI_DTR adds 2 bytes on 8 lines, 1 byte on 4 or 1 line). A
// transfer is only processed at the falling edge after the cycle it came in,
// and CLK stops after the last data edge: without the extra cycle the last
// data would never be stored. The extra bytes themselves are never complete
// and are not stored.
//
// Reads return the transmit buffer (tx_len bytes from address 0), then 0xFF.
// Writes go to the receive buffer from address 0 (at most 256 bytes are
// kept); rx_count says how many bytes arrived.
//
// DQS: driven together with the read data, from the same kind of I/O cell
// register: low in the cycle before the data, then high with the first
// transfer of each cycle and low with the second (edge-aligned, as DTR
// memories do; the Nucleo delays it with its delay block). High impedance
// otherwise. The Nucleo only uses it with q1; with q0 it samples on its own
// clock.
//
// Clocking. CLK comes in on a clock-capable pin and drives:
//  - BUFIO (sck_io): the DDR registers in the I/O cells.
//    * IDELAY + IDDR (SAME_EDGE): samples IO on both edges. CLK reaches the
//      IDDRs through BUFIO about 2.3 ns later than the data, and the Nucleo
//      (with DHQC) changes the data only a quarter period after each edge,
//      so the data is delayed a little to keep the hold time (IN_DELAY,
//      alchitry.xdc). The IDELAYs need the IDELAYCTRL in alchitry_top. At rising edge c_n, Q1
//      takes the sample of c_n and Q2 that of the falling edge before it.
//    * ODDR (SAME_EDGE, clock inverted): at falling edge f_n it takes two
//      values, sends the first from f_n and the second from the next rising
//      edge c_(n+1). The tristate register changes on the falling edge.
//  - BUFR (sck_fab): the logic in the fabric, on the falling edge only.
//
// Cycle n of a transaction is rising edge c_n then falling edge f_n.
// Instruction bits are sampled at c_0..c_7 and decoded at f_7.
//  - Write data cycle n (n >= 8): the controller sends the first transfer for
//    c_n, the second for f_n; both are processed at f_(n+1).
//  - Read data cycle k: the I/O cells send the first transfer at
//    f_(7+DUMMY+k), the second at c_(8+DUMMY+k). Without DQS the controller
//    samples each half a cycle later (plus its delay block).
//
// NCS high asynchronously sets `fresh` and puts the data pins and DQS in high
// impedance, but only once it has lasted (ncs_end below): the Au's own read
// data couples glitches into NCS (IO2 and NCS are a differential pair on the
// board), and a glitch must not switch the drivers off in mid-read. Nothing
// else is reset by NCS: last_rd, last_wr and rx_count keep their values after
// the transaction, so the system side can read them while NCS is high (CLK is
// stopped then, so they are stable).
//
// Clock domain crossing: the transmit buffer and tx_len are written by the
// system side between transfers, the receive buffer and the status outputs
// are read by it after a transfer. All of these are stable for microseconds
// around the moment the other side uses them, so they are not synchronised;
// alchitry.xdc only bounds their routing delay.

`default_nettype none

module ospi_peripheral #(
    parameter int DUMMY = 8,            // dummy cycles before read data, 2..15
    parameter int IN_DELAY = 0          // IDELAY taps on the IO inputs, 0..31 (78 ps each)
) (
    input  wire        clk,             // system clock (buffer access)
    // OCTOSPI pins
    input  wire        sck,             // CLK, a clock-capable pin
    input  wire        ncs,             // chip select, active low
    inout  wire  [7:0] io,
    output wire        dqs,             // read data strobe
    // transmit buffer, written by the system side
    input  wire        tx_we,
    input  wire  [7:0] tx_waddr,
    input  wire  [7:0] tx_wdata,
    input  wire  [7:0] tx_len,          // bytes a read returns before the 0xFF filler
    // receive buffer, read by the system side
    input  wire  [7:0] rx_raddr,
    output wire  [7:0] rx_rdata,
    // last transaction (SCK domain: use only while NCS is high)
    output logic       last_rd = 1'b0,  // it was a read
    output logic       last_wr = 1'b0,  // it was a write
    output logic [8:0] rx_count = '0,   // bytes written by it (0..256)
    output logic       ncs_idle,        // NCS high, filtered and synchronised to clk
    // DEBUG: the last opcode as received (0xA5 until the first decode)
    output logic [7:0] dbg_op = 8'hA5
);

    if (DUMMY < 2 || DUMMY > 15)
        $error("DUMMY must be 2..15");
    if (IN_DELAY < 0 || IN_DELAY > 31)
        $error("IN_DELAY must be 0..31");

    localparam logic [7:0] OP_WRITE_1 = 8'h0E;
    localparam logic [7:0] OP_READ_1  = 8'h0D;
    localparam logic [7:0] OP_WRITE_4 = 8'h3E;
    localparam logic [7:0] OP_READ_4  = 8'h6D;
    localparam logic [7:0] OP_WRITE_8 = 8'h8E;
    localparam logic [7:0] OP_READ_8  = 8'h8D;
    localparam logic [7:0] OP_LOOP    = 8'h10;  // added for the loopback opcodes

    typedef enum logic [1:0] { W1, W4, W8 } width_t;

    typedef enum logic [2:0] {
        INSTR,      // receiving the opcode
        DUMMY_CYC,  // read: waiting for the data phase
        RD,         // read data: the next falling edge launches a cycle
        WR,         // write data
        SKIP        // unknown opcode: ignore the rest
    } phase_t;

    // ------------------------------------------------------- NCS filter
    // As in ../../nucleo_ospi: IO2 (T7) and NCS (T8) are the two halves of
    // pair L21, and read data with IO2 rising put short glitches on NCS.
    //
    // ncs_hi: NCS synchronised to clk and high (or low) in two samples in a
    // row, so glitches shorter than one clk period (10 ns) never get through.
    // ncs_end = NCS AND ncs_hi:
    //  - NCS falling releases it at once (the first CLK edge follows within
    //    a CLK period, long before ncs_hi could follow),
    //  - NCS rising asserts it 20..40 ns later; then CLK is stopped and the
    //    Nucleo's next transaction is microseconds away,
    //  - a glitch on NCS while ncs_hi is low does nothing.
    (* ASYNC_REG = "TRUE" *) logic [1:0] ncs_sync = 2'b11;
    logic ncs_hi = 1'b1;
    logic ncs_end;

    always_ff @(posedge clk) begin
        ncs_sync <= {ncs_sync[0], ncs};
        if (ncs_sync == 2'b11)
            ncs_hi <= 1'b1;
        else if (ncs_sync == 2'b00)
            ncs_hi <= 1'b0;
    end

    assign ncs_end  = ncs && ncs_hi;
    assign ncs_idle = ncs_hi;

    // --------------------------------------------------------------- clocks
    logic sck_io, sck_fab;

    BUFIO sck_bufio (.I(sck), .O(sck_io));

    BUFR #(.BUFR_DIVIDE("BYPASS")) sck_bufr (
        .I(sck), .O(sck_fab), .CE(1'b1), .CLR(1'b0)
    );

    // ------------------------------------------------- I/O cell registers
    // IDDR and ODDR are I/O cell primitives. The tristate registers are
    // packed there too (IOB TRUE in alchitry.xdc); BUFIO can only clock
    // registers in the I/O cells, so none may be merged: several t_q bits
    // always have the same value (IO4..IO7 for instance), and synthesis
    // would otherwise keep one flip-flop for them in the fabric.
    logic [7:0] io_in;              // from the pins
    logic [7:0] io_dly;             // through the IDELAYs
    logic [7:0] io_out;             // to the pins
    logic [7:0] in_r;               // IDDR Q1: sample of the last rising edge
    logic [7:0] in_f;               // IDDR Q2: sample of the falling edge before it
    logic [7:0] out_a, out_b;       // read data: sent from the next falling / rising edge
    logic [7:0] oe_d;               // drive the pin from the next falling edge
    (* keep = "true" *) logic [7:0] t_q = '1;   // tristate registers, 1 = high impedance

    for (genvar i = 0; i < 8; i++) begin : g_io
        IOBUF io_buf (.I(io_out[i]), .T(t_q[i]), .O(io_in[i]), .IO(io[i]));

        IDELAYE2 #(
            .IDELAY_TYPE("FIXED"), .IDELAY_VALUE(IN_DELAY), .DELAY_SRC("IDATAIN"),
            .REFCLK_FREQUENCY(200.0), .HIGH_PERFORMANCE_MODE("TRUE"),
            .SIGNAL_PATTERN("DATA"), .CINVCTRL_SEL("FALSE"), .PIPE_SEL("FALSE")
        ) in_dly (
            .IDATAIN(io_in[i]), .DATAOUT(io_dly[i]), .DATAIN(1'b0),
            .C(1'b0), .CE(1'b0), .INC(1'b0), .LD(1'b0), .LDPIPEEN(1'b0),
            .REGRST(1'b0), .CINVCTRL(1'b0), .CNTVALUEIN(5'd0), .CNTVALUEOUT()
        );

        IDDR #(
            .DDR_CLK_EDGE("SAME_EDGE"), .INIT_Q1(1'b0), .INIT_Q2(1'b0), .SRTYPE("SYNC")
        ) in_ddr (
            .Q1(in_r[i]), .Q2(in_f[i]), .C(sck_io), .CE(1'b1), .D(io_dly[i]),
            .R(1'b0), .S(1'b0)
        );

        // The output and tristate registers of an I/O cell share one set/reset
        // input, so both get the same asynchronous preset (filtered NCS).
        ODDR #(
            .DDR_CLK_EDGE("SAME_EDGE"), .INIT(1'b1), .SRTYPE("ASYNC"), .IS_C_INVERTED(1'b1)
        ) out_ddr (
            .Q(io_out[i]), .C(sck_io), .CE(1'b1), .D1(out_a[i]), .D2(out_b[i]),
            .R(1'b0), .S(ncs_end)
        );
    end

    // DQS: the same output path as the data
    logic dqs_out;
    logic dqs_a, dqs_b;
    logic dqs_oe_d;
    (* keep = "true" *) logic dqs_t = 1'b1;

    OBUFT dqs_buf (.I(dqs_out), .T(dqs_t), .O(dqs));

    ODDR #(
        .DDR_CLK_EDGE("SAME_EDGE"), .INIT(1'b1), .SRTYPE("ASYNC"), .IS_C_INVERTED(1'b1)
    ) dqs_ddr (
        .Q(dqs_out), .C(sck_io), .CE(1'b1), .D1(dqs_a), .D2(dqs_b),
        .R(1'b0), .S(ncs_end)
    );

    always_ff @(negedge sck_io or posedge ncs_end) begin
        if (ncs_end) begin
            t_q   <= '1;
            dqs_t <= 1'b1;
        end else begin
            t_q   <= ~oe_d;
            dqs_t <= ~dqs_oe_d;
        end
    end

    // --------------------------------------------------------- buffers
    // Two 128 x 8 distributed RAMs per direction, even and odd bytes, so an
    // 8-line cycle can read or write two bytes at once. One side writes, the
    // other reads asynchronously.
    (* ram_style = "distributed" *) logic [7:0] tx_even [128];
    (* ram_style = "distributed" *) logic [7:0] tx_odd  [128];
    (* ram_style = "distributed" *) logic [7:0] rx_even [128];
    (* ram_style = "distributed" *) logic [7:0] rx_odd  [128];

    always_ff @(posedge clk)
        if (tx_we) begin
            if (tx_waddr[0]) tx_odd [tx_waddr[7:1]] <= tx_wdata;
            else             tx_even[tx_waddr[7:1]] <= tx_wdata;
        end

    assign rx_rdata = rx_raddr[0] ? rx_odd[rx_raddr[7:1]] : rx_even[rx_raddr[7:1]];

    // ------------------------------------------------------ SCK domain
    // `fresh`: set while NCS is high, cleared by the first falling edge.
    // So it is 1 exactly while f_0 is being processed.
    logic fresh = 1'b1;

    always_ff @(negedge sck_fab or posedge ncs_end) begin
        if (ncs_end)
            fresh <= 1'b1;
        else
            fresh <= 1'b0;
    end

    phase_t     phase   = SKIP;
    width_t     width   = W1;
    logic [2:0] ibit    = '0;       // instruction bits received
    logic [6:0] ishift  = '0;       // instruction bits so far
    logic [3:0] dcnt    = '0;       // dummy cycles left
    logic [1:0] sl      = '0;       // 1 line: cycle within the byte (2 bits each)
    logic       wfirst  = 1'b0;     // write: f_8, nothing to process yet
    logic [7:0] d0_prev = '0;       // write: first transfer of the previous cycle
    logic [5:0] wsh     = '0;       // write, 1 line: bits of the current byte so far
    logic [7:0] rd_b0   = 8'hff;    // read: the byte(s) being sent
    logic [7:0] rd_b1   = 8'hff;
    logic [8:0] rd_addr = '0;       // read: the next byte to load
    logic       loop    = 1'b0;     // loopback opcode: read the receive buffer

    logic [7:0] op;
    assign op = {ishift, in_r[0]};

    logic last_sl;                  // this cycle completes a byte
    assign last_sl = width != W1 || sl == 2'd3;

    // read: the next byte(s) from the transmit buffer, 0xFF after tx_len,
    // or for a loop read from the receive buffer
    logic [8:0] rd_next;
    logic [7:0] tx_b0, tx_b1;
    logic [7:0] lp_b0, lp_b1;
    logic [7:0] src_b0, src_b1;
    assign rd_next = rd_addr + 9'd1;
    assign tx_b0 = rd_addr < {1'b0, tx_len}
                 ? (rd_addr[0] ? tx_odd[rd_addr[7:1]] : tx_even[rd_addr[7:1]]) : 8'hff;
    assign tx_b1 = rd_next < {1'b0, tx_len} ? tx_odd[rd_addr[7:1]] : 8'hff;   // 8 lines: rd_addr is even
    assign lp_b0 = rd_addr[0] ? rx_odd[rd_addr[7:1]] : rx_even[rd_addr[7:1]];
    assign lp_b1 = rx_odd[rd_addr[7:1]];
    assign src_b0 = loop ? lp_b0 : tx_b0;
    assign src_b1 = loop ? lp_b1 : tx_b1;

    // read: load the next byte(s) at this edge (the cycle launched at the
    // next falling edge is the first to use them)
    logic dummy_last;               // read: the last dummy cycle
    assign dummy_last = phase == DUMMY_CYC && dcnt == 4'd1;
    logic load;
    assign load = dummy_last || (phase == RD && last_sl);

    // write: the two transfers of the previous cycle
    logic [7:0] wa, wb;
    assign wa = d0_prev;
    assign wb = in_f;

    // write: the byte(s) completed by this cycle
    logic       rx_we;
    logic       we_even, we_odd;
    logic [7:0] wd_even, wd_odd;
    always_comb begin
        case (width)
            W8:      {wd_even, wd_odd} = {wa, wb};
            W4:      {wd_even, wd_odd} = {2{wa[3:0], wb[3:0]}};
            default: {wd_even, wd_odd} = {2{wsh, wa[0], wb[0]}};
        endcase
        // W8 writes both banks every cycle; W1/W4 alternate on rx_count[0]
        we_even = rx_we && (width == W8 || !rx_count[0]);
        we_odd  = rx_we && (width == W8 ||  rx_count[0]);
    end

    assign rx_we = !fresh && phase == WR && !wfirst && last_sl && !rx_count[8];

    always_ff @(negedge sck_fab) begin
        if (we_even) rx_even[rx_count[7:1]] <= wd_even;
        if (we_odd)  rx_odd [rx_count[7:1]] <= wd_odd;
    end

    always_ff @(negedge sck_fab) begin
        d0_prev <= in_r;
        if (fresh) begin
            // f_0: instruction bit 7
            phase    <= INSTR;
            ibit     <= 3'd1;
            ishift   <= {6'b0, in_r[0]};
            rd_addr  <= '0;
            rx_count <= '0;
            last_rd  <= 1'b0;
            last_wr  <= 1'b0;
        end else begin
            case (phase)
                INSTR: begin
                    ishift <= op[6:0];
                    ibit   <= ibit + 3'd1;
                    sl     <= '0;
                    wfirst <= 1'b1;
                    dcnt   <= 4'(DUMMY - 1);
                    if (ibit == 3'd7) begin
                        dbg_op <= op;   // DEBUG
                        phase <= SKIP;
                        loop  <= 1'b0;
                        case (op)
                            OP_WRITE_1: begin phase <= WR;        width <= W1; last_wr <= 1'b1; end
                            OP_WRITE_4: begin phase <= WR;        width <= W4; last_wr <= 1'b1; end
                            OP_WRITE_8: begin phase <= WR;        width <= W8; last_wr <= 1'b1; end
                            OP_READ_1:  begin phase <= DUMMY_CYC; width <= W1; last_rd <= 1'b1; end
                            OP_READ_4:  begin phase <= DUMMY_CYC; width <= W4; last_rd <= 1'b1; end
                            OP_READ_8:  begin phase <= DUMMY_CYC; width <= W8; last_rd <= 1'b1; end
                            // loopback: no last_wr / last_rd, see the top of this file
                            OP_WRITE_1 + OP_LOOP: begin phase <= WR;        width <= W1; end
                            OP_WRITE_4 + OP_LOOP: begin phase <= WR;        width <= W4; end
                            OP_WRITE_8 + OP_LOOP: begin phase <= WR;        width <= W8; end
                            OP_READ_1 + OP_LOOP:  begin phase <= DUMMY_CYC; width <= W1; loop <= 1'b1; end
                            OP_READ_4 + OP_LOOP:  begin phase <= DUMMY_CYC; width <= W4; loop <= 1'b1; end
                            OP_READ_8 + OP_LOOP:  begin phase <= DUMMY_CYC; width <= W8; loop <= 1'b1; end
                            default: ;
                        endcase
                    end
                end
                DUMMY_CYC: begin
                    dcnt <= dcnt - 4'd1;
                    if (dummy_last)
                        phase <= RD;
                end
                RD:
                    sl <= sl + 2'd1;
                WR:
                    if (wfirst)
                        wfirst <= 1'b0;
                    else begin
                        wsh <= {wsh[3:0], wa[0], wb[0]};
                        sl  <= sl + 2'd1;
                        if (rx_we)
                            rx_count <= rx_count + (width == W8 ? 9'd2 : 9'd1);
                    end
                default: ;  // SKIP
            endcase

            if (load) begin
                rd_b0   <= src_b0;
                rd_b1   <= src_b1;
                rd_addr <= rd_addr + (width == W8 ? 9'd2 : 9'd1);
            end
        end
    end

    // ------------------------------------------------------ read output
    // What the I/O cells send from the next falling edge (out_a, dqs_a) and
    // the rising edge after it (out_b, dqs_b). 1-line reads use IO1 (the
    // controller's input in single mode), 4-line reads IO0..IO3, 8-line
    // reads IO0..IO7.
    //
    // Start driving one cycle before the first data cycle (the controller
    // released the bus after the instruction): the tristate buffer turns
    // on more slowly than the data changes, and this gives it two
    // periods (a multicycle path in alchitry.xdc). DQS is low in that
    // cycle (the preamble).
    // Not at f_0: phase is still left over from the previous transaction.
    logic drive;
    assign drive = !fresh && (phase == RD || dummy_last);

    always_comb begin
        out_a = 8'hff;
        out_b = 8'hff;
        case (width)
            W8: begin
                out_a = rd_b0;
                out_b = rd_b1;
                oe_d  = 8'hff;
            end
            W4: begin
                out_a[3:0] = rd_b0[7:4];
                out_b[3:0] = rd_b0[3:0];
                oe_d       = 8'h0f;
            end
            default: begin
                out_a[1] = rd_b0[{~sl, 1'b1}];      // bits 7, 5, 3, 1
                out_b[1] = rd_b0[{~sl, 1'b0}];      // bits 6, 4, 2, 0
                oe_d     = 8'h02;
            end
        endcase
        if (!drive)
            oe_d = 8'h00;
    end

    assign dqs_oe_d = drive;
    assign dqs_a    = !fresh && phase == RD;
    assign dqs_b    = 1'b0;

endmodule

`default_nettype wire
