// OCTOSPI peripheral for the NUCLEO-H723ZG (Nucleo_OSPI firmware), SDR,
// clock mode 0 (CLK low while NCS is high).
//
// Transaction format (see ../README.md):
//
//   instruction  8 cycles, always 1 line (IO0), MSB first: the opcode
//   dummy        DUMMY cycles, reads only (bus turnaround + prefetch)
//   data         any number of bytes on 1, 4 or 8 lines, MSB first
//
//   opcode  meaning                        lines (instruction-address-data)
//   0x02    write (controller -> Au)       1-0-1
//   0x03    read  (Au -> controller)       1-0-1, data on IO1
//   0x32    write                          1-0-4
//   0x6B    read                           1-0-4
//   0x82    write                          1-0-8
//   0x8B    read                           1-0-8
//
//   loopback (Nucleo_OSPI's r<n> test), opcode + 0x10:
//   0x12    loop write                     1-0-1
//   0x13    loop read                      1-0-1, data on IO1
//   0x42    loop write                     1-0-4
//   0x7B    loop read                      1-0-4
//   0x92    loop write                     1-0-8
//   0x9B    loop read                      1-0-8
//
// The first six are the usual SPI flash opcodes for those line counts.
// Because the opcode itself says how many lines the data uses, the bus width
// needs no separate setting here. Any other opcode is ignored (the Au never
// drives the bus and the data is discarded).
//
// A loop write stores its data in the receive buffer like a write, but sets
// neither last_wr nor last_rd, so the system side doesn't echo it to the
// serial port (which would take 2.6 ms for 256 bytes at 1 Mbaud). A loop
// read returns the receive buffer from address 0, i.e. what the last write
// stored, with no 0xFF filler (beyond 256 bytes it wraps around).
//
// Reads return the transmit buffer (tx_len bytes from address 0), then 0xFF.
// Writes go to the receive buffer from address 0 (at most 256 bytes are
// kept); rx_count says how many bytes arrived.
//
// Clocking. CLK comes in on a clock-capable pin and drives:
//  - BUFIO (sck_io): the registers in the I/O cells. That is the fastest
//    path from the CLK pin to an I/O register.
//    * input registers sample IO on the rising edge, where the controller
//      expects us to sample (it changes IO on the falling edge),
//    * output and tristate registers change on the falling edge, as a flash
//      memory does. The controller samples half a cycle later on the rising
//      edge, or a full cycle later with its sample shift on (s1 in
//      Nucleo_OSPI), which is what makes higher CLK rates possible.
//  - BUFR (sck_fab): the logic in the fabric, on the falling edge only. Each
//    falling edge processes the sample taken on the rising edge just before
//    it. CLK falls once more after the last rising edge, so the last write
//    byte is processed before NCS goes high.
//
// Cycle n of a transaction is rising edge c_n then falling edge f_n.
// Instruction bits are sampled at c_0..c_7 and decoded at f_7. A read's data
// cycle k is launched at f_(7+DUMMY+k) and sampled by the controller at
// c_(8+DUMMY+k) (no sample shift) or f_(8+DUMMY+k) (sample shift).
//
// NCS high asynchronously sets `fresh` and puts the data pins in high
// impedance, but only once it has lasted (ncs_end below): the Au's own read
// data couples glitches into NCS (IO2 and NCS are a differential pair on the
// board), and a glitch must not switch the drivers off in mid-read. Nothing else is reset by NCS: last_rd, last_wr and rx_count
// keep their values after the transaction, so the system side can read
// them while NCS is high (CLK is stopped then, so they are stable).
//
// Clock domain crossing: the transmit buffer and tx_len are written by the
// system side between transfers, the receive buffer and the status outputs
// are read by it after a transfer. All of these are stable for microseconds
// around the moment the other side uses them, so they are not synchronised;
// alchitry.xdc only bounds their routing delay.

`default_nettype none

module ospi_peripheral #(
    parameter int DUMMY = 8             // dummy cycles before read data, 2..15
) (
    input  wire        clk,             // system clock (buffer access)
    // OCTOSPI pins
    input  wire        sck,             // CLK, a clock-capable pin
    input  wire        ncs,             // chip select, active low
    inout  wire  [7:0] io,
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
    output logic       ncs_idle         // NCS high, filtered and synchronised to clk
);

    if (DUMMY < 2 || DUMMY > 15)
        $error("DUMMY must be 2..15");

    localparam logic [7:0] OP_WRITE_1 = 8'h02;
    localparam logic [7:0] OP_READ_1  = 8'h03;
    localparam logic [7:0] OP_WRITE_4 = 8'h32;
    localparam logic [7:0] OP_READ_4  = 8'h6B;
    localparam logic [7:0] OP_WRITE_8 = 8'h82;
    localparam logic [7:0] OP_READ_8  = 8'h8B;
    localparam logic [7:0] OP_LOOP    = 8'h10;  // added for the loopback opcodes

    typedef enum logic [1:0] { W1, W4, W8 } width_t;

    typedef enum logic [2:0] {
        INSTR,      // receiving the opcode
        DUMMY_CYC,  // read: waiting for the data phase
        RD,         // read data: the next falling edge launches a slice
        WR,         // write data
        SKIP        // unknown opcode: ignore the rest
    } phase_t;

    // ------------------------------------------------------- NCS filter
    // On hardware, 4..6 read data lines rising together (IO2 among them)
    // put a short high glitch on NCS: IO2 (T7) and NCS (T8) are the two
    // halves of pair L21, side by side on the board. Used directly, the
    // glitch switched the drivers off for the rest of the read.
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
    // All three are packed into the I/O cells (IOB TRUE in alchitry.xdc).
    // BUFIO can only clock registers there, so none may be merged: several
    // t_q bits always have the same value (IO4..IO7 for instance), and
    // synthesis would otherwise keep one flip-flop for them in the fabric.
    logic [7:0] io_in;                              // from the pins
    (* keep = "true" *) logic [7:0] io_q;           // sampled on the rising edge
    logic [7:0] out_d;                              // read data: next value
    (* keep = "true" *) logic [7:0] out_q;          // read data register
    logic [7:0] oe_d;                               // drive the pin from the next falling edge
    (* keep = "true" *) logic [7:0] t_q = '1;       // tristate register, 1 = high impedance

    for (genvar i = 0; i < 8; i++) begin : g_io
        IOBUF io_buf (.I(out_q[i]), .T(t_q[i]), .O(io_in[i]), .IO(io[i]));
    end

    always_ff @(posedge sck_io)
        io_q <= io_in;

    // The output and tristate registers of an I/O cell share one set/reset
    // input, so both get the same asynchronous preset (filtered NCS).
    always_ff @(negedge sck_io or posedge ncs_end) begin
        if (ncs_end) begin
            out_q <= '1;
            t_q   <= '1;
        end else begin
            out_q <= out_d;
            t_q   <= ~oe_d;
        end
    end

    // --------------------------------------------------------- buffers
    // 256 x 8 distributed RAM each: one side writes, the other reads
    // asynchronously.
    (* ram_style = "distributed" *) logic [7:0] tx_mem [256];
    (* ram_style = "distributed" *) logic [7:0] rx_mem [256];

    always_ff @(posedge clk)
        if (tx_we)
            tx_mem[tx_waddr] <= tx_wdata;

    assign rx_rdata = rx_mem[rx_raddr];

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
    logic [2:0] sl      = '0;       // slice of the current byte (1-line: bit, 4-line: nibble)
    logic [6:0] wsh     = '0;       // write: slices of the current byte so far
    logic [7:0] rd_byte = 8'hff;    // read: the byte being sent
    logic [8:0] rd_addr = '0;       // read: the next byte to load
    logic       loop    = 1'b0;     // loopback opcode: read the receive buffer

    logic [7:0] op;
    assign op = {ishift, io_q[0]};

    logic last_sl;                  // this is the last slice of the byte
    always_comb begin
        case (width)
            W8:      last_sl = 1'b1;
            W4:      last_sl = sl[0];
            default: last_sl = sl == 3'd7;
        endcase
    end

    // read: the next byte from the transmit buffer, 0xFF after tx_len bytes,
    // or for a loop read from the receive buffer
    logic [7:0] tx_byte;
    assign tx_byte = loop ? rx_mem[rd_addr[7:0]]
                   : rd_addr < {1'b0, tx_len} ? tx_mem[rd_addr[7:0]] : 8'hff;

    // read: load the next byte at this edge (the slice launched at the next
    // falling edge is its first)
    logic load;
    assign load = (phase == DUMMY_CYC && dcnt == 4'd1) || (phase == RD && last_sl);

    // write: the byte completed by this sample
    logic [7:0] wbyte;
    always_comb begin
        case (width)
            W8:      wbyte = io_q;
            W4:      wbyte = {wsh[3:0], io_q[3:0]};
            default: wbyte = {wsh, io_q[0]};
        endcase
    end

    logic rx_we;
    assign rx_we = !fresh && phase == WR && last_sl && !rx_count[8];

    always_ff @(negedge sck_fab)
        if (rx_we)
            rx_mem[rx_count[7:0]] <= wbyte;

    always_ff @(negedge sck_fab) begin
        if (fresh) begin
            // f_0: instruction bit 7
            phase    <= INSTR;
            ibit     <= 3'd1;
            ishift   <= {6'b0, io_q[0]};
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
                    dcnt   <= 4'(DUMMY - 1);
                    if (ibit == 3'd7) begin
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
                    if (dcnt == 4'd1)
                        phase <= RD;
                end
                RD:
                    sl <= last_sl ? '0 : sl + 3'd1;
                WR: begin
                    wsh <= width == W4 ? {3'b0, io_q[3:0]} : {wsh[5:0], io_q[0]};
                    sl  <= last_sl ? '0 : sl + 3'd1;
                    if (last_sl && !rx_count[8])
                        rx_count <= rx_count + 9'd1;
                end
                default: ;  // SKIP
            endcase

            if (load) begin
                rd_byte <= tx_byte;
                rd_addr <= rd_addr + 9'd1;
            end
        end
    end

    // ------------------------------------------------------ read output
    // What the I/O cells launch at the next falling edge. 1-line reads use
    // IO1 (the controller's input in single mode), 4-line reads IO0..IO3
    // (high nibble first), 8-line reads IO0..IO7.
    always_comb begin
        out_d = 8'hff;
        oe_d  = 8'h00;
        case (width)
            W8:      out_d      = rd_byte;
            W4:      out_d[3:0] = sl[0] ? rd_byte[3:0] : rd_byte[7:4];
            default: out_d[1]   = rd_byte[~sl];
        endcase
        // Start driving one cycle before the first data cycle (the controller
        // released the bus after the instruction): the tristate buffer turns
        // on more slowly than the data changes, and this gives it two
        // periods (a multicycle path in alchitry.xdc).
        // Not at f_0: phase is still left over from the previous transaction.
        if (!fresh && (phase == RD || (phase == DUMMY_CYC && dcnt == 4'd1))) begin
            case (width)
                W8:      oe_d = 8'hff;
                W4:      oe_d = 8'h0f;
                default: oe_d = 8'h02;
            endcase
        end
    end

endmodule

`default_nettype wire
