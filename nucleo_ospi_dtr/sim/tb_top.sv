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
// The first round checks the input delay opcode (0xD0): the power-up taps in
// the status, PRBS writes at several data taps and CLK taps, per-line masks.
// Then a loopback round for each width (loop write, loop read twice, no
// serial output, no DRQ), and rounds for the 4 KB loop buffer (4096 bytes,
// past 256 on 4 and 1 line, 2 bytes, a 4100-byte write that wraps). The last normal round reads 196 and writes 256
// bytes (the most the Au keeps), so the echo FIFO fills up and COPY has to
// wait for it. The round after that puts 3 ns high glitches on NCS in the
// middle of the read and the write, as the Au's own read data did on
// hardware: they must be ignored. Before those two, the same tests with SDR
// data (sdr_mode: SDR opcodes, one transfer per cycle), with and without the
// controller's sample shift.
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

    // LED_MODE 2 (alchitry_top): led[3:0] = the bus phase now, led[7:4]
    // stretched. Each phase must show up at some point, and the raw phase
    // LEDs must be off while NCS is high, from 100 ns after it rose (the NCS
    // filter, fresh, then the 2-FF synchroniser: ~50 ns)
    logic [3:0] led_phase_seen = '0;
    realtime ncs_rose = 0;
    always @(posedge ncs)
        ncs_rose = $realtime;
    always @(posedge clk) begin
        led_phase_seen <= led_phase_seen | led[3:0];
        if (ncs && $realtime - ncs_rose > 100ns && led[3:0] != '0) begin
            $error("%0t: phase LEDs %b with NCS high", $time, led[3:0]);
            errors++;
        end
    end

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
    // SDR data (Nucleo_OSPI_DTR s1, s2): SDR opcodes, writes change IO at the
    // falling edge, reads are sampled at the next rising edge after the Au
    // sends (sdr_shift: at the falling edge after that, the sample shift)
    bit sdr_mode  = 1'b0;
    bit sdr_shift = 1'b0;

    function automatic u8 read_op(int width);
        if (sdr_mode)
            return (width == 8 ? 8'h8B : width == 4 ? 8'h6B : 8'h03) + (loop_ops ? 8'h10 : 8'h00);
        return (width == 8 ? 8'h8D : width == 4 ? 8'h6D : 8'h0D) + (loop_ops ? 8'h10 : 8'h00);
    endfunction

    function automatic u8 write_op(int width);
        if (sdr_mode)
            return (width == 8 ? 8'h82 : width == 4 ? 8'h32 : 8'h02) + (loop_ops ? 8'h10 : 8'h00);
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

    // instruction: 8 SDR cycles on IO0, then with has_addr a 32-bit address
    // (the PRBS seed), SDR on IO0 too. Returns at the last falling edge
    // (f_7 or f_39), with IO0 still driven (the caller continues or
    // releases it).
    task automatic send_op(input u8 op, input bit has_addr = 1'b0,
                           input logic [31:0] addr = '0);
        bit b[$];
        for (int k = 7; k >= 0; k--) b.push_back(op[k]);
        if (has_addr)
            for (int k = 31; k >= 0; k--) b.push_back(addr[k]);
        m_ncs = 1'b0;
        m_oe  = 8'h01;
        m_out = {7'h7f, b[0]};
        #(T / 2);
        foreach (b[c]) begin
            m_clk = 1'b1;
            #(T / 2);
            m_clk = 1'b0;
            if (c < b.size() - 1) begin
                m_out[0] = b[c + 1];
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
    // op 0: the (loop) write opcode for the width; has_addr: send a seed
    task automatic ospi_write(input int width, input bytes_t data, input u8 op = 8'h00,
                              input bit has_addr = 1'b0, input logic [31:0] addr = '0);
        bytes_t s;
        u8      oe = width == 8 ? 8'hff : width == 4 ? 8'h0f : 8'h01;
        data.push_back(8'hff);
        if (width == 8 && !sdr_mode) data.push_back(8'hff);
        s = to_slices(data, width);
        send_op(op != 8'h00 ? op : write_op(width), has_addr, addr);
        if (sdr_mode) begin
            // a transfer per cycle, changed at the falling edge (send_op
            // returned at one), sampled at the rising edge
            m_oe = oe;
            foreach (s[j]) begin
                m_out = s[j];
                #(T / 2);
                m_clk = 1'b1;           // c_8, c_9, ...: samples s[j]
                #(T / 2);
                m_clk = 1'b0;
                if (j == glitch_at) ncs_glitch();
            end
            end_xfer();
            return;
        end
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
                             output bytes_t data, input u8 op = 8'h00,
                             input bit has_addr = 1'b0, input logic [31:0] addr = '0);
        int nt = n * tpb(width);        // transfers
        u8  smp[$];
        u8  cur = '0;
        data = {};
        send_op(op != 8'h00 ? op : read_op(width), has_addr, addr);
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
        if (sdr_mode)
            // one transfer per cycle
            for (int j = 0; j < nt; j++) begin
                if (!sdr_shift) smp.push_back(m_in);
                m_clk = 1'b1;
                #(T / 2);
                if (sdr_shift) smp.push_back(m_in);
                m_clk = 1'b0;
                if (j == glitch_at) ncs_glitch();
                #(T / 2);
            end
        else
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
            $error("bus contention: %b at %0t, t_q %b phase %0d op %h", m_in, $time, dut.ospi.t_q, dut.ospi.phase, dut.ospi.dbg_op);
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
    // More than 256 bytes: PRBS data (pattern repeats every 256 bytes, so it
    // would hide a loop buffer address bit that is ignored).
    task automatic loop_round(int i, int width, bit use_dqs, int n);
        bytes_t wdata;
        bytes_t rdata;

        // (not ?: : xsim makes a 1-byte queue of a conditional between queues)
        if (n > 256)
            wdata = prbs(32'hC0DE_0000 + i, n);
        else
            wdata = pattern(i, n);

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

    // loop write of more than the loop buffer holds (4096): the bytes after
    // 4096 are dropped, a loop read wraps around to address 0
    task automatic loop_wrap_round(int i, int width, int n);
        bytes_t wdata = prbs(32'hBEEF_0000 + i, n);
        bytes_t want, rdata;

        $display("%0t: round %0d: loopback wrap, %0d line(s), %0d bytes", $time, i, width, n);
        for (int k = 0; k < n; k++)
            want.push_back(wdata[k % 4096]);
        loop_ops = 1'b1;
        ospi_write(width, wdata);
        #1000;
        ospi_read(width, n, 1'b1, rdata);
        compare("loop READ (wrap)", rdata, want);
        loop_ops = 1'b0;
        #1000;                          // NCS high before the next round
    endtask

    // ---------------------------------------------------------------- PRBS
    // Reference LFSR, written out bit by bit (see ospi_peripheral.sv):
    // byte = low byte of the state, then 8 Galois steps, taps 0x80200003;
    // seed 0 means 0xFFFFFFFF.
    function automatic bytes_t prbs(logic [31:0] seed, int n);
        bytes_t p;
        logic [31:0] s = seed == 0 ? 32'hFFFFFFFF : seed;
        for (int k = 0; k < n; k++) begin
            p.push_back(s[7:0]);
            repeat (8) begin
                if (s[0]) s = (s >> 1) ^ 32'h80200003;
                else      s = s >> 1;
            end
        end
        return p;
    endfunction

    // DTR 0xA_ / 0xB_ / 0xC_ + lines, SDR 0xE_ / 0xF_ / 0x5_ + lines
    function automatic u8 pw_op(int width);
        return (sdr_mode ? 8'hE0 : 8'hA0) | u8'(width);
    endfunction
    function automatic u8 pr_op(int width);
        return (sdr_mode ? 8'hF0 : 8'hB0) | u8'(width);
    endfunction
    function automatic u8 st_op(int width);
        return (sdr_mode ? 8'h50 : 8'hC0) | u8'(width);
    endfunction

    function automatic int be(bytes_t b, int off, int len);
        int v = 0;
        for (int k = 0; k < len; k++) v = (v << 8) | b[off + k];
        return v;
    endfunction

    int exp_xfers = 0;                  // PRBS writes so far
    int exp_badx  = 0;                  // of these with a bad byte
    u8  exp_tap[8] = '{default: 8'd12}; // IDELAY taps: IN_DELAY in alchitry_top
    u8  exp_ctap   = 8'd0;              // CLK IDELAY tap: CLK_DELAY

    task automatic check_status(int width, bit use_dqs, logic [31:0] seed,
                                int cnt, int bad, int first, int bits);
        bytes_t st, want;
        ospi_read(width, 31, use_dqs, st, st_op(width));
        want = '{seed[31:24], seed[23:16], seed[15:8], seed[7:0],
                 u8'(cnt >> 8), u8'(cnt), u8'(bad >> 8), u8'(bad),
                 u8'(first >> 8), u8'(first), u8'(bits), 8'h5A,
                 u8'(exp_xfers >> 24), u8'(exp_xfers >> 16), u8'(exp_xfers >> 8), u8'(exp_xfers),
                 u8'(exp_badx >> 24), u8'(exp_badx >> 16), u8'(exp_badx >> 8), u8'(exp_badx)};
        foreach (exp_tap[k]) want.push_back(exp_tap[k]);
        want.push_back(exp_ctap);
        want.push_back(8'hff);
        want.push_back(8'hff);
        compare("status", st, want);
    endtask

    // set input delay (0xD0): tap for the lines in mask (0 = all). The
    // controller sends only the instruction and the address.
    task automatic set_delay(int tap, u8 mask);
        #500;                           // NCS high long enough after the last one
        send_op(8'hD0, 1'b1, {8'h00, mask, 3'b000, 5'(tap), 8'h00});
        end_xfer();
        foreach (exp_tap[k])
            if (mask == 0 || mask[k]) exp_tap[k] = u8'(tap);
    endtask

    // the same for CLK's IDELAY (address bit 24; the mask is ignored)
    task automatic set_clk_delay(int tap);
        #500;
        send_op(8'hD0, 1'b1, {8'h01, 8'h5A, 3'b000, 5'(tap), 8'h00});
        end_xfer();
        exp_ctap = u8'(tap);
    endtask

    // input delay: power-up value, set all lines, PRBS writes still clean at
    // several taps, per-line masks; then back to IN_DELAY
    task automatic delay_round(int i);
        logic [31:0] seed = 32'hCAFE_0000 + i * 2;
        int taps[4] = '{0, 12, 24, 12};
        int ctaps[3] = '{12, 24, 0};    // with the data taps at 0
        $display("%0t: round %0d: input delay", $time, i);
        rxq.delete();
        // first round: nothing since power-up but the taps (IN_DELAY,
        // CLK_DELAY)
        check_status(8, 1'b1, 32'h0, 0, 0, 16'hffff, 0);
        foreach (taps[t]) begin
            set_delay(taps[t], 8'h00);
            #500;
            ospi_write(8, prbs(seed, 64), pw_op(8), 1'b1, seed);
            exp_xfers++;
            #500;
            check_status(8, 1'b1, seed, 64, 0, 16'hffff, 0);
        end
        // CLK delayed instead of the data (reads with DQS: the read data
        // goes out later too, DQS with it)
        set_delay(0, 8'h00);
        foreach (ctaps[t]) begin
            set_clk_delay(ctaps[t]);
            #500;
            ospi_write(8, prbs(seed, 64), pw_op(8), 1'b1, seed);
            exp_xfers++;
            #500;
            check_status(8, 1'b1, seed, 64, 0, 16'hffff, 0);
        end
        set_delay(3, 8'h81);            // IO0 and IO7
        #500;
        set_delay(17, 8'h10);           // IO4
        #500;
        check_status(8, 1'b1, seed, 64, 0, 16'hffff, 0);
        // a set_delay mustn't change the PRBS statistics, and with 4 lines
        // only the taps of IO0..IO3 matter: write with 4 lines
        #500;
        ospi_write(4, prbs(seed, 32), pw_op(4), 1'b1, seed);
        exp_xfers++;
        #500;
        check_status(4, 1'b0, seed, 32, 0, 16'hffff, 0);
        set_delay(12, 8'h00);
        #500;
        check_status(8, 1'b0, seed, 32, 0, 16'hffff, 0);
        #(20 * BIT_NS);
        if (rxq.size() != 0) begin
            $error("delay: %0d bytes on the serial port", rxq.size());
            errors++;
        end
        if (drq) begin
            $error("delay: DRQ raised");
            errors++;
        end
    endtask

    // PRBS read, PRBS write (clean, then with two bad bytes), status after
    // each write, loop read of what the bad write stored; no serial output,
    // no DRQ
    task automatic prbs_round(int i, int width, bit use_dqs, int n, logic [31:0] seed);
        bytes_t ref_data = prbs(seed, n);
        bytes_t rdata, wdata;

        $display("%0t: round %0d: PRBS, %0d line(s), DQS %0d, %0d bytes, seed %h",
                 $time, i, width, use_dqs, n, seed);
        rxq.delete();
        ospi_read(width, n, use_dqs, rdata, pr_op(width), 1'b1, seed);
        compare("PRBS READ", rdata, ref_data);
        #1000;
        ospi_write(width, ref_data, pw_op(width), 1'b1, seed);
        exp_xfers++;
        #1000;
        check_status(width, use_dqs, seed, n, 0, 16'hffff, 0);
        // two bad bytes: bit 3 of byte 5, bit 0 of byte 9
        wdata = ref_data;
        wdata[5] ^= 8'h08;
        wdata[9] ^= 8'h01;
        #1000;
        ospi_write(width, wdata, pw_op(width), 1'b1, seed);
        exp_xfers++;
        exp_badx++;
        #1000;
        check_status(width, use_dqs, seed, n, 2, 5, 8'h09);
        #1000;
        ospi_read(width, n, use_dqs, rdata, read_op(width) + 8'h10);
        compare("loop READ after PRBS write", rdata, wdata);
        #(20 * BIT_NS);
        if (rxq.size() != 0) begin
            $error("PRBS: %0d bytes on the serial port", rxq.size());
            errors++;
        end
        if (drq) begin
            $error("PRBS: DRQ raised");
            errors++;
        end
    endtask

    initial begin
        automatic int n = 0;
        automatic int widths[3] = '{1, 4, 8};
        #200 rst_n = 1'b1;
        #1000 monitor_on = 1'b1;
        wait (dut.ospi.dly_init[8]);    // the power-up IDELAY load (2.55 us after RDY)
        #100;
        delay_round(n);
        n++;
        for (int s = 0; s < 2; s++)
            foreach (widths[w]) begin
                round(n, widths[w], s[0], 3 + 9 * n, 64, 64);   // lines 12..57 bytes
                n++;
            end
        // loopback for each width, 256 bytes for 8 lines; then the normal
        // path must still work
        foreach (widths[w]) begin
            loop_round(n, widths[w], 1'b1, widths[w] == 8 ? 256 : 64);
            n++;
        end
        // the 4 KB loop buffer (block RAM): full on 8 lines, past 256 bytes on
        // 4 and 1 line (the even/odd bank alternation), 1 line without DQS,
        // the shortest transfer (its only write is done at f_0 of the read),
        // and a write longer than the buffer (wraps)
        loop_round(n, 8, 1'b1, 4096);
        n++;
        loop_round(n, 4, 1'b1, 600);
        n++;
        loop_round(n, 1, 1'b0, 300);
        n++;
        loop_round(n, 8, 1'b1, 2);
        n++;
        loop_wrap_round(n, 8, 4100);
        n++;
        // PRBS for each width with and without DQS, 8 lines also 196 bytes
        // and seed 0
        for (int s = 0; s < 2; s++)
            foreach (widths[w]) begin
                prbs_round(n, widths[w], s[0], widths[w] == 1 ? 24 : 64, 32'h1234_5678 + n * 32'h9E37_79B9);
                n++;
            end
        prbs_round(n, 8, 1'b1, 196, 32'h0);
        n++;
        // longer than the receive buffer: checked and stored in the loop buffer
        prbs_round(n, 8, 1'b1, 1000, 32'h0BAD_5EED);
        n++;
        // seeds whose PRBS writes failed on hardware (2026-12-07, f80 l8):
        // clean PRBS writes, the status must show no bad byte
        begin
            automatic logic [31:0] hw_seeds[] = '{
                32'hd1c0791c, 32'hee467f54, 32'h58d086a4, 32'hb9e1f7c0, 32'h8c067e4c,
                32'h237d0c24, 32'h3bcbdc88, 32'h9b85d4c0, 32'h2fe9615a, 32'h12fd25dc};
            $display("%0t: round %0d: PRBS writes with %0d hardware seeds", $time, n, hw_seeds.size());
            foreach (hw_seeds[k]) begin
                ospi_write(8, prbs(hw_seeds[k], 8), pw_op(8), 1'b1, hw_seeds[k]);
                exp_xfers++;
                #500;
                check_status(8, 1'b1, hw_seeds[k], 8, 0, 16'hffff, 0);
                #500;
            end
            n++;
        end
        // SDR data: normal, loopback (4 KB on 8 lines, past 256 bytes on 4
        // lines, 2 bytes), PRBS and status for each width, with and without
        // the sample shift; a glitch round; then the DTR rounds below must
        // still work
        sdr_mode = 1'b1;
        for (int s = 0; s < 2; s++) begin
            sdr_shift = s[0];
            foreach (widths[w]) begin
                round(n, widths[w], 1'b0, 5 + 7 * n % 50, 64, 63);
                n++;
                loop_round(n, widths[w], 1'b0, widths[w] == 8 ? 257 : 33);
                n++;
                prbs_round(n, widths[w], 1'b0, widths[w] == 1 ? 24 : 65, 32'h5D5D_0000 + n * 32'h9E37_79B9);
                n++;
            end
        end
        loop_round(n, 8, 1'b0, 4096);
        n++;
        loop_round(n, 4, 1'b0, 300);
        n++;
        loop_round(n, 8, 1'b0, 2);
        n++;
        glitch_at = 20;
        round(n, 8, 1'b0, 40, 64, 64);
        n++;
        glitch_at = -1;
        sdr_mode  = 1'b0;
        sdr_shift = 1'b0;
        round(n, 8, 1'b1, 64, 196, 256);
        n++;
        glitch_at = 20;
        round(n, 8, 1'b1, 40, 64, 64);
        n++;
        glitch_at = -1;
        if (led_phase_seen != 4'hf || led[7:4] != 4'hf) begin
            $error("phase LEDs: seen %b, stretched %b (want 1111, 1111)", led_phase_seen, led[7:4]);
            errors++;
        end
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
