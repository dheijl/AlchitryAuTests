// Top level: the DTR version of ../nucleo_ospi (octal SPI with a transfer on
// each CLK edge), for the NUCLEO-H723ZG running Nucleo_OSPI_DTR. Only the
// OCTOSPI peripheral differs; this file just adds the DQS pin.
//
// Characters received on the USB serial port are echoed back and stored in
// the transmit buffer. A newline (or a full buffer) raises DRQ. The Nucleo
// then reads the buffer (READ transaction: the line, then 0xFF filler) and
// writes its test text (WRITE transaction). The bytes it wrote are echoed to
// the serial port, and the next line can start.
//
// Serial port: 1 Mbaud, 8N1, the Au's second FTDI port (see
// ../nucleo_spi/sck_sv/src/alchitry_top.sv for picocom settings), or
// serial_test.py.

`default_nettype none

module alchitry_top (
    input  wire        clk,     // 100 MHz
    input  wire        rst_n,   // reset button, active low
    output logic [7:0] led,
    input  wire        usb_rx,  // USB -> serial
    output logic       usb_tx,  // serial -> USB
    input  wire        sck,     // OCTOSPI CLK
    input  wire        ncs,     // OCTOSPI chip select, active low
    inout  wire  [7:0] io,      // OCTOSPI IO0..IO7
    output wire        dqs,     // OCTOSPI read data strobe (used with the Nucleo's q1)
    output logic       drq      // transfer request to the Nucleo
);

    // Dummy cycles before read data, 3..15. Must match the Nucleo's d<n>
    // (default 8; serial_test.py -i ...,d<n>). The Nucleo's setting changes at
    // run time, this one only with a rebuild and reflash. A mismatch shifts
    // every READ by the difference (writes are not affected). Fewer cycles
    // save little: 5 of ~114 cycles for a 196-byte octal DTR read at DUMMY = 3.
    // RM0468 recommends at least 6 with DQS.
    localparam int DUMMY = 8;

    // Power-up IDELAY taps (78 ps each, plus a fixed part of ~0.7 ns) on the
    // OCTOSPI IO inputs and on CLK; what counts is the difference. The
    // Nucleo changes both at run time (opcode 0xD0, its cw<n> calibration).
    // CLK's IDELAY adds its fixed part to the clock, so IN_DELAY 14 with
    // CLK_DELAY 0 is about what IN_DELAY 5 without a CLK IDELAY was (the
    // timing model's centre; on the hardware writes want a later sample).
    localparam int IN_DELAY  = 12;
    localparam int CLK_DELAY = 0;

    typedef enum logic [1:0] {
        IDLE,           // collecting serial input into the transmit buffer
        REQUESTED,      // DRQ raised, waiting for the first transaction
        BUSY,           // transactions running, waiting for a write to end
        COPY            // echoing the written bytes to the serial port
    } state_t;

    // ---------------------------------------------------------------- reset
    logic rst;

    reset_conditioner reset_cond (
        .clk(clk), .in(~rst_n), .out(rst)
    );

    // ---------------------------------------------------------- serial port
    logic [7:0] rx_data;
    logic       rx_new_data;
    logic       tx_busy;

    uart_rx #(.BAUD(1_000_000), .CLK_FREQ(100_000_000)) rx (
        .clk(clk), .rst(rst),
        .rx(usb_rx), .data(rx_data), .new_data(rx_new_data)
    );

    // ----------------------------------------------- echo FIFO (to serial)
    logic [7:0] echo_din;
    logic       echo_wput;
    logic [7:0] echo_dout;
    logic       echo_full, echo_empty;
    logic       echo_rget;

    assign echo_rget = !echo_empty && !tx_busy;

    fifo #(.WIDTH(8), .ENTRIES(256)) echo (
        .clk(clk), .rst(rst),
        .din(echo_din), .wput(echo_wput), .full(echo_full),
        .dout(echo_dout), .rget(echo_rget), .empty(echo_empty)
    );

    uart_tx #(.BAUD(1_000_000), .CLK_FREQ(100_000_000)) tx (
        .clk(clk), .rst(rst),
        .tx(usb_tx), .busy(tx_busy),
        .data(echo_rget ? echo_dout : 8'h00), .new_data(echo_rget)
    );

    // -------------------------------------------------------------- OCTOSPI
    logic       tx_we;
    logic [7:0] tx_len   = '0;      // bytes in the transmit buffer
    logic [8:0] rx_raddr = '0;      // COPY: next received byte to echo
    logic [7:0] rx_rdata;
    logic       last_rd, last_wr;
    logic [8:0] rx_count;
    logic       ncs_idle;
    logic [7:0] dbg_op;             // DEBUG: last opcode the Au received
    logic [3:0] dbg_phase;          // {write, read, address, command} now (LEDs)

    // ------------------------------------------- IDELAY reference clock
    // The IDELAYs in ospi_peripheral need an IDELAYCTRL with a 200 MHz
    // reference clock: MMCM 100 MHz x 10 / 5.
    logic clk200_mmcm, clk200, mmcm_fb, mmcm_locked, idelay_rdy;

    MMCME2_BASE #(
        .CLKIN1_PERIOD(10.0), .CLKFBOUT_MULT_F(10.0), .CLKOUT0_DIVIDE_F(5.0)
    ) refclk_mmcm (
        .CLKIN1(clk), .CLKFBIN(mmcm_fb), .CLKFBOUT(mmcm_fb), .CLKOUT0(clk200_mmcm),
        .LOCKED(mmcm_locked), .PWRDWN(1'b0), .RST(1'b0),
        .CLKFBOUTB(), .CLKOUT0B(), .CLKOUT1(), .CLKOUT1B(), .CLKOUT2(), .CLKOUT2B(),
        .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6()
    );

    BUFG refclk_bufg (.I(clk200_mmcm), .O(clk200));

    IDELAYCTRL idelayctrl (.REFCLK(clk200), .RST(!mmcm_locked), .RDY(idelay_rdy));

    ospi_peripheral #(.DUMMY(DUMMY), .IN_DELAY(IN_DELAY), .CLK_DELAY(CLK_DELAY)) ospi (
        .clk(clk), .idelay_rdy(idelay_rdy),
        .sck(sck), .ncs(ncs), .io(io), .dqs(dqs),
        .tx_we(tx_we), .tx_waddr(tx_len), .tx_wdata(rx_data), .tx_len(tx_len),
        .rx_raddr(rx_raddr[7:0]), .rx_rdata(rx_rdata),
        .last_rd(last_rd), .last_wr(last_wr), .rx_count(rx_count),
        .ncs_idle(ncs_idle),
        .dbg_op(dbg_op), .dbg_phase(dbg_phase)
    );

    // NCS high, filtered and synchronised (ncs_idle from ospi_peripheral;
    // glitches shorter than 10 ns are ignored). A rising edge = a transaction
    // has ended; last_wr and rx_count are stable from then until NCS goes
    // low again. The Nucleo's software leaves microseconds between
    // transactions, far more than the filter needs to see NCS high.
    logic ncs_prev = 1'b1;
    logic xfer_start, xfer_end;

    always_ff @(posedge clk)
        ncs_prev <= ncs_idle;

    assign xfer_start = ncs_prev && !ncs_idle;
    assign xfer_end   = !ncs_prev && ncs_idle;

    // -------------------------------------------------------- state machine
    state_t state    = IDLE;
    logic   drq_reg  = 1'b0;
    logic   clear_tx = 1'b0;        // COPY: empty the transmit buffer afterwards
    logic   tx_full;

    assign drq     = drq_reg;
    assign tx_full = tx_len == 8'hff;

    // COPY reads the receive buffer through a register (rx_byte), so it
    // works every other cycle: copy_ph 0 sets the address, 1 writes the
    // byte to the echo FIFO. Plenty fast for a 1 Mbaud serial port, and it
    // keeps the distributed RAM's read mux out of the FIFO's input path.
    logic [7:0] rx_byte = '0;
    logic       copy_ph = 1'b0;

    always_ff @(posedge clk)
        rx_byte <= rx_rdata;

    // Data routing:
    //  IDLE: serial byte -> echo FIFO (dropped if full) and transmit buffer
    //  COPY: received byte -> echo FIFO
    // Serial input outside IDLE is dropped.
    always_comb begin
        echo_din  = 8'h00;
        echo_wput = 1'b0;
        tx_we     = 1'b0;

        case (state)
            IDLE:
                if (rx_new_data) begin
                    echo_din  = rx_data;
                    echo_wput = !echo_full;
                    tx_we     = !tx_full;
                end
            COPY:
                if (copy_ph && rx_raddr != rx_count && !echo_full) begin
                    echo_din  = rx_byte;
                    echo_wput = 1'b1;
                end
            default: ;
        endcase
    end

    always_ff @(posedge clk) begin
        if (tx_we)
            tx_len <= tx_len + 8'd1;

        case (state)
            IDLE: begin
                // request a transfer on newline or full buffer
                if (rx_new_data &&
                    (rx_data == 8'h0a || tx_len == 8'hfe || tx_full)) begin
                    drq_reg <= 1'b1;
                    state   <= REQUESTED;
                end else if (xfer_end && last_wr) begin
                    // a write without DRQ (Nucleo 't' command): echo it, but
                    // keep the line being typed
                    clear_tx <= 1'b0;
                    rx_raddr <= '0;
                    copy_ph  <= 1'b0;
                    state    <= COPY;
                end
            end
            REQUESTED:  // wait for chip select
                if (xfer_start) begin
                    drq_reg <= 1'b0;
                    state   <= BUSY;
                end
            BUSY:       // reads may come first; a write ends the exchange
                if (xfer_end && last_wr) begin
                    clear_tx <= 1'b1;
                    rx_raddr <= '0;
                    copy_ph  <= 1'b0;
                    state    <= COPY;
                end
            COPY:
                if (rx_raddr == rx_count) begin
                    if (clear_tx)
                        tx_len <= '0;
                    state <= IDLE;
                end else if (!copy_ph) begin
                    copy_ph  <= 1'b1;   // rx_byte <= byte at rx_raddr
                end else if (!echo_full) begin
                    copy_ph  <= 1'b0;   // written to the echo FIFO
                    rx_raddr <= rx_raddr + 9'd1;
                end
            default:
                state <= IDLE;
        endcase

        if (rst) begin
            state   <= IDLE;
            drq_reg <= 1'b0;
            tx_len  <= '0;
        end
    end

    // ----------------------------------------------------------------- LEDs
    // LED_MODE: 0 = status bits (led_status), 1 = the last opcode received
    // (debugging), 2 = the bus phases (led_phase, default).
    localparam int LED_MODE = 2;

    logic [7:0] led_status;
    logic [7:0] led_phase;

    assign led = LED_MODE == 1 ? dbg_op : LED_MODE == 2 ? led_phase : led_status;

    // Bus phases. The phases are far too short to see (command 8 CLK
    // cycles, ~0.1 us at 80 MHz; a 4 KB data phase ~26 us), so each one
    // gets two LEDs, in the order write, read (dummy cycles + data),
    // address (PRBS seed), command (opcode):
    //   led[7:4]  stretched: on for PHASE_HOLD after the phase last occurred
    //             ("it happens")
    //   led[3:0]  the phase itself: brightness = share of the time spent in it
    // dbg_phase comes from the SCK domain; the shortest phase (8 CLK cycles,
    // 89 ns at 90 MHz) spans several clk periods, so the 2-FF synchroniser
    // can't miss one. The sck -> clk set_max_delay in alchitry.xdc covers
    // the path.
    localparam int PHASE_HOLD = 3_000_000;  // clk cycles, 30 ms
    (* ASYNC_REG = "TRUE" *) logic [3:0] phase_s1 = '0, phase_s2 = '0;
    logic [21:0] phase_hold [4] = '{default: '0};
    logic [3:0]  phase_seen;

    always_ff @(posedge clk) begin
        phase_s1 <= dbg_phase;
        phase_s2 <= phase_s1;
    end

    for (genvar p = 0; p < 4; p++) begin : g_phase_led
        always_ff @(posedge clk)
            if (phase_s2[p])
                phase_hold[p] <= 22'(PHASE_HOLD);
            else if (phase_hold[p] != '0)
                phase_hold[p] <= phase_hold[p] - 22'd1;
        assign phase_seen[p] = phase_hold[p] != '0;
    end

    assign led_phase = {phase_seen, phase_s2};

    assign led_status = {
        ~ncs,           // 7: selected
        last_rd,        // 6: last transaction was a read
        last_wr,        // 5: last transaction was a write
        drq_reg,        // 4
        tx_full,        // 3: transmit buffer full
        state == COPY,  // 2: echoing received bytes
        echo_full,      // 1
        echo_empty      // 0
    };

endmodule

`default_nettype wire
