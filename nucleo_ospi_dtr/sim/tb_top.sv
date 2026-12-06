// Testbench for the whole design (alchitry_top): a serial port model on the
// USB side and an OCTOSPI controller model in DTR mode (like Nucleo_OSPI_DTR)
// on the other, with 1 ns wire delays each way. For each bus width (1, 4, 8
// lines) and read sampling (own clock, DQS) it does what serial_test.py and
// the Nucleo do:
//
//   1. send a line on the serial port, wait for DRQ
//   2. READ: must return the line, then 0xFF filler
//   3. WRITE: a test pattern, plus the extra cycle the Au needs
//   4. the serial port must echo the line, then the written bytes
//
// The controller model:
//  - writes: changes IO a quarter cycle after each CLK edge (DHQC),
//  - reads without DQS: samples each transfer half a cycle after the edge
//    the Au sent it on (SSHIFT must be 0 in DTR),
//  - reads with DQS: samples a quarter cycle after each DQS edge (what the
//    delay block is for).
//
// Then a loopback round for each width (loop write, loop read twice, no
// serial output, no DRQ). The last normal round reads 196 and writes 256
// bytes (the most the Au keeps), so the echo FIFO fills up and COPY has to
// wait for it. The round after that puts 3 ns high glitches on NCS in the
// middle of the read and the write, as the Au's own read data did on
// hardware: they must be ignored.
// Ends with: done: <n> rounds, <e> errors

`default_nettype none

module tb;
    timeunit 1ns;
    timeprecision 1ps;

    typedef logic [7:0] u8;
    typedef u8 bytes_t[$];

    localparam int  DUMMY  = 8;         // as in alchitry_top
    localparam real T      = 10.0;      // CLK period: 100 MHz
    localparam real BIT_NS = 1000.0;    // 1 Mbaud

    logic clk = 1'b0;
    always #5 clk = ~clk;               // 100 MHz system clock

    logic       rst_n  = 1'b0;
    logic [7:0] led;
    logic       usb_rx = 1'b1;
    wire        usb_tx;
    wire        drq;

    // controller side, 1 ns wires each way
    logic       m_clk = 1'b0, m_ncs = 1'b1;
    logic [7:0] m_out = 8'hff;
    logic [7:0] m_oe  = 8'h00;
    wire        sck, ncs, dqs, m_dqs;
    wire  [7:0] io, m_in;

    assign #1 sck  = m_clk;
    assign #1 ncs  = m_ncs;
    assign #1 m_in = io;
    assign #1 m_dqs = dqs;
    pulldown (dqs);                     // PB2's pull-down on the Nucleo
    for (genvar i = 0; i < 8; i++) begin : g_io
        assign #1 io[i] = m_oe[i] ? m_out[i] : 1'bz;
        pullup (io[i]);                 // the Nucleo's weak pull-ups
    end

    alchitry_top dut (
        .clk(clk), .rst_n(rst_n), .led(led),
        .usb_rx(usb_rx), .usb_tx(usb_tx),
        .sck(sck), .ncs(ncs), .io(io), .dqs(dqs), .drq(drq)
    );

    int errors = 0;
    int glitch_at = -1;                 // data cycle with an NCS glitch (-1: none)

    // a short high pulse on NCS just after a falling CLK edge
    task automatic ncs_glitch();
        fork
            begin
                #1 m_ncs = 1'b1;
                #3 m_ncs = 1'b0;
            end
        join_none
    endtask

    // ---------------------------------------------------------- serial port
    task automatic uart_send(input u8 b);
        usb_rx = 1'b0;
        #(BIT_NS);
        for (int i = 0; i < 8; i++) begin
            usb_rx = b[i];
            #(BIT_NS);
        end
        usb_rx = 1'b1;
        #(BIT_NS);
    endtask

    u8  rxq[$];                         // bytes received from the Au
    bit monitor_on = 1'b0;


    initial begin
        u8 b;
        wait (monitor_on);
        forever begin
            @(negedge usb_tx);
            #(1.5 * BIT_NS);
            for (int i = 0; i < 8; i++) begin
                b[i] = usb_tx;
                #(BIT_NS);
            end
            rxq.push_back(b);
        end
    end

    // ---------------------------------------------------- OCTOSPI controller
    // loopback opcodes (opcode + 0x10) instead of the normal ones
    bit loop_ops = 1'b0;

    function automatic u8 read_op(int width);
        return (width == 8 ? 8'h8D : width == 4 ? 8'h6D : 8'h0D) + (loop_ops ? 8'h10 : 8'h00);
    endfunction

    function automatic u8 write_op(int width);
        return (width == 8 ? 8'h8E : width == 4 ? 8'h3E : 8'h0E) + (loop_ops ? 8'h10 : 8'h00);
    endfunction

    // transfers per byte
    function automatic int tpb(int width);
        return width == 8 ? 1 : width == 4 ? 2 : 8;
    endfunction

    // the IO bus value for each transfer (CLK edge) of a write
    function automatic bytes_t to_slices(bytes_t data, int width);
        bytes_t s;
        foreach (data[i]) begin
            if (width == 8)
                s.push_back(data[i]);
            else if (width == 4) begin
                s.push_back({4'hf, data[i][7:4]});
                s.push_back({4'hf, data[i][3:0]});
            end else
                for (int b = 7; b >= 0; b--)
                    s.push_back({7'h7f, data[i][b]});
        end
        return s;
    endfunction

    // instruction: 8 SDR cycles on IO0. Returns at the falling edge f_7,
    // with IO0 released (read) or still driven (write: the caller continues).
    task automatic send_op(input u8 op);
        m_ncs = 1'b0;
        m_oe  = 8'h01;
        m_out = {7'h7f, op[7]};
        #(T / 2);
        for (int c = 0; c < 8; c++) begin
            m_clk = 1'b1;
            #(T / 2);
            m_clk = 1'b0;
            if (c < 7) begin
                m_out[0] = op[6 - c];
                #(T / 2);
            end
        end
    endtask

    task automatic end_xfer();
        #(T / 2);
        m_oe  = 8'h00;
        m_ncs = 1'b1;
        #(2 * T);
    endtask

    // DTR write: each transfer goes out a quarter cycle after the CLK edge
    // before the one it is sampled on (DHQC). One extra cycle at the end
    // (Nucleo_OSPI_DTR adds 2 bytes on 8 lines, 1 byte otherwise).
    task automatic ospi_write(input int width, input bytes_t data);
        bytes_t s;
        u8      oe = width == 8 ? 8'hff : width == 4 ? 8'h0f : 8'h01;
        data.push_back(8'hff);
        if (width == 8) data.push_back(8'hff);
        s = to_slices(data, width);
        send_op(write_op(width));
        #(T / 4);
        m_oe  = oe;
        m_out = s[0];
        #(T / 4);
        foreach (s[j]) begin
            m_clk = ~m_clk;             // c_8, f_8, c_9, ...: samples s[j]
            if (j == glitch_at) ncs_glitch();
            #(T / 4);
            if (j + 1 < s.size())
                m_out = s[j + 1];
            #(T / 4);
        end
        end_xfer();
    endtask

    // DTR read of n bytes. Without DQS each transfer is sampled half a cycle
    // after the edge the Au sends it on, i.e. on the next edge; with DQS a
    // quarter cycle after each DQS edge.
    task automatic ospi_read(input int width, input int n, input bit use_dqs,
                             output bytes_t data);
        int nt = n * tpb(width);        // transfers
        u8  smp[$];
        u8  cur = '0;
        data = {};
        send_op(read_op(width));
        m_oe = 8'h00;                   // released at the last falling edge
        // DQS sampler; DQS stays low until the first data transfer
        if (use_dqs)
            fork
                for (int j = 0; j < nt; j++) begin
                    if (j % 2 == 0) @(posedge m_dqs);
                    else            @(negedge m_dqs);
                    #(T / 4);
                    smp.push_back(m_in);
                end
            join_none
        #(T / 2);
        repeat (DUMMY) begin
            m_clk = 1'b1;
            #(T / 2);
            m_clk = 1'b0;
            #(T / 2);
        end
        // data cycles; the Au's first transfer went out at the last dummy
        // falling edge
        for (int j = 0; j < nt; j++) begin
            if (!use_dqs) smp.push_back(m_in);
            m_clk = ~m_clk;
            if (j == glitch_at) ncs_glitch();
            #(T / 2);
        end
        // the OCTOSPI may add a few clock cycles after the last data
        repeat (2) begin
            m_clk = 1'b1;
            #(T / 2);
            m_clk = 1'b0;
            #(T / 2);
        end
        disable fork;
        if (smp.size() != nt) begin
            $error("READ: %0d of %0d transfers sampled", smp.size(), nt);
            errors++;
        end
        foreach (smp[j]) begin
            if (width == 8)      cur = smp[j];
            else if (width == 4) cur = {cur[3:0], smp[j][3:0]};
            else                 cur = {cur[6:0], smp[j][1]};
            if (j % tpb(width) == tpb(width) - 1)
                data.push_back(cur);
        end
        end_xfer();
    endtask

    // the Au must not drive the bus while it is selected but not reading
    always @(m_in)
        if (m_oe != 8'h00 && $isunknown(m_in & m_oe)) begin
            $error("bus contention: %b", m_in);
            errors++;
        end

    // --------------------------------------------------------------- checks
    function automatic bytes_t make_line(int i, int len);
        bytes_t l;
        string  head = $sformatf("%06d ", i);
        for (int k = 0; k < len - 1; k++)
            l.push_back(k < head.len() ? u8'(head[k]) : u8'(8'h21 + (i + k) % 94));
        l.push_back(8'h0a);
        return l;
    endfunction

    function automatic bytes_t pattern(int i, int n);
        bytes_t p;
        for (int k = 0; k < n; k++)
            p.push_back(u8'(k * 7 + i * 13 + 1));
        return p;
    endfunction

    task automatic compare(string what, bytes_t got, bytes_t want);
        if (got.size() != want.size()) begin
            $error("%s: got %0d bytes, expected %0d", what, got.size(), want.size());
            errors++;
            return;
        end
        foreach (want[k])
            if (got[k] !== want[k]) begin
                $error("%s byte %0d: got %h expected %h", what, k, got[k], want[k]);
                errors++;
                return;
            end
    endtask

    task automatic round(int i, int width, bit use_dqs, int len, int nread, int nwrite);
        bytes_t line = make_line(i, len);
        bytes_t wdata = pattern(i, nwrite);
        bytes_t rdata, want;
        int     timeout;

        $display("%0t: round %0d: %0d line(s), DQS %0d, line %0d, read %0d, write %0d",
                 $time, i, width, use_dqs, len, nread, nwrite);
        rxq.delete();
        foreach (line[k])
            uart_send(line[k]);

        timeout = 0;
        while (!drq && timeout < 1000) begin
            #10;
            timeout++;
        end
        if (!drq) begin
            $error("no DRQ");
            errors++;
            return;
        end

        ospi_read(width, nread, use_dqs, rdata);
        want = line;
        while (want.size() < nread) want.push_back(8'hff);
        compare("READ", rdata, want);
        #100;
        if (drq) begin
            $error("DRQ still high after the read");
            errors++;
        end

        #1000;
        ospi_write(width, wdata);

        want = {line, wdata};
        timeout = 0;
        while (rxq.size() < want.size() && timeout < want.size() * 12 + 100) begin
            #(BIT_NS);
            timeout++;
        end
        #(20 * BIT_NS);                 // anything extra?
        compare("serial", rxq, want);
    endtask

    // loopback (r<n> in the Nucleo firmware): loop write, loop read, which
    // must return the written data; neither may reach the serial port or
    // raise DRQ
    task automatic loop_round(int i, int width, bit use_dqs, int n);
        bytes_t wdata = pattern(i, n);
        bytes_t rdata;

        $display("%0t: round %0d: loopback, %0d line(s), DQS %0d, %0d bytes",
                 $time, i, width, use_dqs, n);
        rxq.delete();
        loop_ops = 1'b1;
        ospi_write(width, wdata);
        #1000;
        ospi_read(width, n, use_dqs, rdata);
        compare("loop READ", rdata, wdata);
        // twice: a loop read must not change what the next one returns
        #1000;
        ospi_read(width, n, use_dqs, rdata);
        compare("second loop READ", rdata, wdata);
        loop_ops = 1'b0;
        #(20 * BIT_NS);
        if (rxq.size() != 0) begin
            $error("loopback: %0d bytes on the serial port", rxq.size());
            errors++;
        end
        if (drq) begin
            $error("loopback: DRQ raised");
            errors++;
        end
    endtask

    initial begin
        automatic int n = 0;
        automatic int widths[3] = '{1, 4, 8};
        #200 rst_n = 1'b1;
        #1000 monitor_on = 1'b1;
        #1000;
        for (int s = 0; s < 2; s++)
            foreach (widths[w]) begin
                round(n, widths[w], s[0], 12 + 9 * n, 64, 64);
                n++;
            end
        // loopback for each width, 256 bytes for 8 lines; then the normal
        // path must still work
        foreach (widths[w]) begin
            loop_round(n, widths[w], 1'b1, widths[w] == 8 ? 256 : 64);
            n++;
        end
        round(n, 8, 1'b1, 64, 196, 256);
        n++;
        glitch_at = 20;
        round(n, 8, 1'b1, 40, 64, 64);
        n++;
        glitch_at = -1;
        $display("done: %0d rounds, %0d errors", n, errors);
        $finish;
    end

    initial begin
        #50ms;
        $error("timeout");
        $display("done: timeout, %0d errors", errors + 1);
        $finish;
    end

endmodule

`default_nettype wire
