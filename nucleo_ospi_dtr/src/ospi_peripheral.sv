// OCTOSPI peripheral for the NUCLEO-H723ZG (Nucleo_OSPI_DTR firmware):
// SDR instruction, DTR (double transfer rate) or SDR data, clock mode 0 (CLK
// low while NCS is high). The opcode says which (see "SDR data" below). The
// older SDR-only design is ../../nucleo_ospi.
//
// Transaction format (see ../README.md):
//
//   instruction  8 cycles, SDR, always 1 line (IO0), MSB first: the opcode
//   address      PRBS opcodes only: 32 cycles, SDR, 1 line (IO0), MSB first:
//                the seed
//   dummy        DUMMY cycles, reads only (bus turnaround + prefetch)
//   data         DTR: a transfer on each CLK edge, on 1, 4 or 8 lines, MSB
//                first. Per cycle: 8 lines 2 bytes, 4 lines 1 byte (high
//                nibble on the rising edge), 1 line 2 bits
//                SDR opcodes: a transfer per cycle, MSB first. Per cycle:
//                8 lines 1 byte, 4 lines a nibble (high first), 1 line 1 bit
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
//   PRBS tests (one direction at a time, for delay calibration):
//   0xA1    PRBS write (Au checks)         1-1-1D
//   0xA4    PRBS write                     1-1-4D
//   0xA8    PRBS write                     1-1-8D
//   0xB1    PRBS read  (Au generates)      1-1-1D, data on IO1
//   0xB4    PRBS read                      1-1-4D
//   0xB8    PRBS read                      1-1-8D
//   0xC1    status read                    1-0-1D, data on IO1
//   0xC4    status read                    1-0-4D
//   0xC8    status read                    1-0-8D
//   0xD0    set input or clock delay       1-1-0 (any data is ignored)
//
// These are made-up opcodes (only 0x0D is a flash DTR read), different from
// the SDR ones so that a controller in the wrong mode gets no answer instead
// of garbage. Any other opcode is ignored (the Au never drives the bus and
// the data is discarded).
//
// SDR data (Nucleo_OSPI_DTR s1/s2; the opcodes of ../../nucleo_ospi plus
// PRBS and status): the same functions, data on one edge per cycle
//   0x02    write                          1-0-1
//   0x03    read                           1-0-1, data on IO1
//   0x32    write                          1-0-4
//   0x6B    read                           1-0-4
//   0x82    write                          1-0-8
//   0x8B    read                           1-0-8
//   0x12 0x13 0x42 0x7B 0x92 0x9B          loop write / read (opcode + 0x10)
//   0xE1    PRBS write                     1-1-1   (0xE4: 1-1-4, 0xE8: 1-1-8)
//   0xF1    PRBS read                      1-1-1, data on IO1 (0xF4, 0xF8)
//   0x51    status read                    1-0-1, data on IO1 (0x54, 0x58)
// 0xD0 has no data phase and serves both modes. Everything below applies to
// SDR as well, with these differences:
//  - write data: the controller changes IO at the falling edge, the Au
//    samples at the rising edge (IDDR Q1); the sample of cycle n is
//    processed at f_(n+1) like DTR data (from the register d0_prev, so a
//    full period). One extra CLK cycle is needed again: Nucleo_OSPI_DTR adds
//    1 byte to SDR writes on any width.
//  - read data cycle k: one byte / nibble / bit, sent from f_(7+DUMMY+k)
//    for the whole cycle (both ODDR inputs the same). The controller samples
//    it at c_(8+DUMMY+k), or at f_(8+DUMMY+k) with its sample shift.
//  - DQS toggles as in DTR; the controller doesn't use it in SDR.
//
// A loop write stores its data like a write, but sets neither last_wr nor
// last_rd, so the system side doesn't echo it to the serial port (which
// would take 2.6 ms for 256 bytes at 1 Mbaud). Every write (normal, loop,
// PRBS) also goes to the loop buffer (block RAM, LOOP_LEN = 4096 bytes); a
// loop read returns it from address 0, i.e. what the last write stored,
// with no 0xFF filler (beyond 4096 bytes it wraps around).
//
// PRBS data: a 32-bit Galois LFSR, taps 32,22,2,1 (mask 0x80200003),
// loaded with the seed from the address phase (seed 0 -> 0xFFFFFFFF, an
// LFSR must not be all zeros). Each byte is the low byte of the state,
// after which the state advances 8 steps:
//     byte = s & 0xFF;  repeat 8: s = (s >> 1) ^ (s & 1 ? 0x80200003 : 0)
// A PRBS read sends that sequence (any length, no filler). A PRBS write
// compares each byte with it; the data is also stored in the receive buffer
// as by a loop write (a loop read returns what arrived), no echo, no DRQ.
//
// Set input delay: the address phase gives an IDELAY tap (78 ps each) for
// the IO inputs or for CLK, i.e. where the Au samples write data and
// instructions. Delaying the data samples earlier in each transfer,
// delaying CLK samples later (and sends read data later):
//    bits 12..8   tap, 0..31
//    bits 23..16  which IO lines (bit n = IOn), 0 = all
//    bit 24       1: the tap is for CLK (bits 23..16 are ignored)
// (Bit 0 can't be used: the OCTOSPI clears it in octal DTR.) The taps are
// loaded once NCS is high again, so the transaction itself is sampled with
// the old ones. At power-up the lines get IN_DELAY, CLK gets CLK_DELAY.
// Status bytes 20..27 show what each line has, byte 28 the CLK tap.
//
// Status read: 29 bytes (then 0xFF), multi-byte values big-endian:
//    0..3   seed of the last PRBS read or write, as received
//    4..5   bytes checked by the last PRBS write
//    6..7   bad bytes in it
//    8..9   index of the first bad byte (0xFFFF: none)
//   10      OR of (received XOR expected) over its bytes: the bad bits
//   11      0x5A (to recognise a status read)
//   12..15  PRBS writes since power-up (wraps)
//   16..19  of these, writes with a bad byte (wraps)
//   20..27  IDELAY tap of IO0..IO7 (as the IDELAYs report it)
//   28      IDELAY tap of CLK
// The check is pipelined, so the last byte of a PRBS write is counted at
// the first CLK edge of the next transaction and the two counters include
// that write from its second edge on (NCS high has no clock edge to do it
// at). A status read right after a PRBS write sees all of it. The Nucleo
// uses differences of the counters, so nothing needs clearing.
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
// kept, for the system side's echo) and to the loop buffer (4096); rx_count
// says how many bytes the receive buffer got.
//
// DQS: driven together with the read data, from the same kind of I/O cell
// register: low in the cycle before the data, then high with the first
// transfer of each cycle and low with the second (edge-aligned, as DTR
// memories do; the Nucleo delays it with its delay block). High impedance
// otherwise. The Nucleo only uses it with q1; with q0 it samples on its own
// clock.
//
// Clocking. CLK comes in on a clock-capable pin and drives:
// It first passes an IDELAY (sck_dly, VAR_LOAD like the data inputs, tap
// CLK_DELAY at power-up, then opcode 0xD0 with bit 24), then drives:
//  - BUFIO (sck_io): the DDR registers in the I/O cells.
//    * IDELAY + IDDR (SAME_EDGE): samples IO on both edges. CLK reaches the
//      IDDRs through BUFIO about 2.3 ns later than the data, and the Nucleo
//      (with DHQC) changes the data only a quarter period after each edge,
//      so the data is delayed a little to keep the hold time (IN_DELAY at
//      power-up, then opcode 0xD0; alchitry.xdc). The IDELAYs are in
//      VAR_LOAD mode, loaded from the clk domain while NCS is high, and
//      need the IDELAYCTRL in alchitry_top. At rising edge c_n, Q1
//      takes the sample of c_n and Q2 that of the falling edge before it.
//    * ODDR (SAME_EDGE, clock inverted): at falling edge f_n it takes two
//      values, sends the first from f_n and the second from the next rising
//      edge c_(n+1). The tristate register changes on the falling edge.
//  - BUFR (sck_fab): the logic in the fabric, on the falling edge only.
//
// Cycle n of a transaction is rising edge c_n then falling edge f_n.
// Instruction bits are sampled at c_0..c_7, stored at f_7 and decoded at f_8.
//  - Write data cycle n (n >= 8): the controller sends the first transfer for
//    c_n, the second for f_n; both are processed at f_(n+1).
//  - Read data cycle k: the I/O cells send the first transfer at
//    f_(7+DUMMY+k), the second at c_(8+DUMMY+k). Without DQS the controller
//    samples each half a cycle later (plus its delay block).
//  - With an address phase (PRBS opcodes) its bits are sampled at
//    c_8..c_39, the seed is complete at f_39 (the LFSR is loaded from it at
//    f_40), and everything above moves 32 cycles later (write data from
//    cycle 40, dummy cycles from cycle 40).
//
// Half-cycle paths. The IDDR outputs change at a rising edge and the fabric
// logic takes them at the falling edge after it: half a period, minus the
// BUFIO/BUFR skew. So whatever the IDDR outputs feed at a falling edge is
// kept to a register or one LUT (shift registers, write data, the PRBS
// compare). The opcode is only stored at f_7 and decoded at f_8 (f_8 has
// nothing else to do: no write data is complete yet and the first dummy
// cycle is simply counted there); the seed is only stored at f_39, the LFSR
// loaded from it at f_40 (a PRBS write's first data is processed at f_41,
// a PRBS read's first byte loaded at f_(38+DUMMY)), and the line mask of a
// set input delay is expanded in the clk domain.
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
    parameter int DUMMY = 8,            // dummy cycles before read data, 3..15
    parameter int IN_DELAY = 0,         // IDELAY taps on the IO inputs at power-up, 0..31 (78 ps each)
    parameter int CLK_DELAY = 0         // IDELAY taps on CLK at power-up, 0..31
) (
    input  wire        clk,             // system clock (buffer access)
    input  wire        idelay_rdy,      // IDELAYCTRL RDY (asynchronous): the power-up tap load waits for it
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
    output logic [8:0] rx_count,        // bytes it put in the receive buffer (0..256)
    output logic       ncs_idle,        // NCS high, filtered and synchronised to clk
    // DEBUG: the last opcode as received (0xA5 until the first decode)
    output logic [7:0] dbg_op = 8'hA5,
    // the phase of the transaction now: {write, read, address, command}, at
    // most one set, all 0 while NCS is high. Combinational from the SCK
    // domain and the NCS pin, not registered, so a synchroniser can catch
    // a glitch where the inputs change: for LEDs only, never for logic
    output wire  [3:0] dbg_phase
);

    // 3: the opcode is decoded at f_8, the first dummy cycle (see above)
    if (DUMMY < 3 || DUMMY > 15) begin : g_chk_dummy
        $error("DUMMY must be 3..15");
    end
    if (IN_DELAY < 0 || IN_DELAY > 31) begin : g_chk_in_delay
        $error("IN_DELAY must be 0..31");
    end
    if (CLK_DELAY < 0 || CLK_DELAY > 31) begin : g_chk_clk_delay
        $error("CLK_DELAY must be 0..31");
    end

    localparam logic [7:0] OP_WRITE_1 = 8'h0E;
    localparam logic [7:0] OP_READ_1  = 8'h0D;
    localparam logic [7:0] OP_WRITE_4 = 8'h3E;
    localparam logic [7:0] OP_READ_4  = 8'h6D;
    localparam logic [7:0] OP_WRITE_8 = 8'h8E;
    localparam logic [7:0] OP_READ_8  = 8'h8D;
    localparam logic [7:0] OP_LOOP    = 8'h10;  // added for the loopback opcodes
    localparam logic [7:0] OP_PW_1    = 8'hA1;  // PRBS write
    localparam logic [7:0] OP_PW_4    = 8'hA4;
    localparam logic [7:0] OP_PW_8    = 8'hA8;
    localparam logic [7:0] OP_PR_1    = 8'hB1;  // PRBS read
    localparam logic [7:0] OP_PR_4    = 8'hB4;
    localparam logic [7:0] OP_PR_8    = 8'hB8;
    localparam logic [7:0] OP_ST_1    = 8'hC1;  // status read
    localparam logic [7:0] OP_ST_4    = 8'hC4;
    localparam logic [7:0] OP_ST_8    = 8'hC8;
    localparam logic [7:0] OP_DLY     = 8'hD0;  // set input delay
    // SDR data
    localparam logic [7:0] OP_SWRITE_1 = 8'h02;
    localparam logic [7:0] OP_SREAD_1  = 8'h03;
    localparam logic [7:0] OP_SWRITE_4 = 8'h32;
    localparam logic [7:0] OP_SREAD_4  = 8'h6B;
    localparam logic [7:0] OP_SWRITE_8 = 8'h82;
    localparam logic [7:0] OP_SREAD_8  = 8'h8B;
    localparam logic [7:0] OP_SPW_1    = 8'hE1; // PRBS write
    localparam logic [7:0] OP_SPW_4    = 8'hE4;
    localparam logic [7:0] OP_SPW_8    = 8'hE8;
    localparam logic [7:0] OP_SPR_1    = 8'hF1; // PRBS read
    localparam logic [7:0] OP_SPR_4    = 8'hF4;
    localparam logic [7:0] OP_SPR_8    = 8'hF8;
    localparam logic [7:0] OP_SST_1    = 8'h51; // status read
    localparam logic [7:0] OP_SST_4    = 8'h54;
    localparam logic [7:0] OP_SST_8    = 8'h58;
    // loopback: opcode + OP_LOOP
    localparam logic [7:0] OP_LWRITE_1  = OP_WRITE_1  + OP_LOOP;    // 0x1E
    localparam logic [7:0] OP_LREAD_1   = OP_READ_1   + OP_LOOP;    // 0x1D
    localparam logic [7:0] OP_LWRITE_4  = OP_WRITE_4  + OP_LOOP;    // 0x4E
    localparam logic [7:0] OP_LREAD_4   = OP_READ_4   + OP_LOOP;    // 0x7D
    localparam logic [7:0] OP_LWRITE_8  = OP_WRITE_8  + OP_LOOP;    // 0x9E
    localparam logic [7:0] OP_LREAD_8   = OP_READ_8   + OP_LOOP;    // 0x9D
    localparam logic [7:0] OP_SLWRITE_1 = OP_SWRITE_1 + OP_LOOP;    // 0x12
    localparam logic [7:0] OP_SLREAD_1  = OP_SREAD_1  + OP_LOOP;    // 0x13
    localparam logic [7:0] OP_SLWRITE_4 = OP_SWRITE_4 + OP_LOOP;    // 0x42
    localparam logic [7:0] OP_SLREAD_4  = OP_SREAD_4  + OP_LOOP;    // 0x7B
    localparam logic [7:0] OP_SLWRITE_8 = OP_SWRITE_8 + OP_LOOP;    // 0x92
    localparam logic [7:0] OP_SLREAD_8  = OP_SREAD_8  + OP_LOOP;    // 0x9B

    localparam logic [31:0] LFSR_TAPS = 32'h80200003;
    localparam logic [31:0] SEED0     = 32'hFFFFFFFF;  // used for seed 0
    localparam int unsigned NSTAT     = 29;            // status bytes
    localparam int unsigned LOOP_LEN  = 4096;          // loop buffer bytes (block RAM)
    localparam int          LA        = $clog2(LOOP_LEN); // loop buffer address bits

    // 8 LFSR steps (one byte)
    function automatic logic [31:0] lfsr_step8(input logic [31:0] s_in);
        logic [31:0] s = s_in;  // a copy: Vivado warns when an input is assigned
        for (int i = 0; i < 8; i++)
            s = (s >> 1) ^ ({32{s[0]}} & LFSR_TAPS);
        return s;
    endfunction

    typedef enum logic [1:0] { W1, W4, W8 } width_t;

    // where read data comes from
    typedef enum logic [1:0] {
        S_TX,       // transmit buffer, 0xFF after tx_len
        S_LOOP,     // receive buffer (loop read)
        S_PRBS,     // the LFSR
        S_STAT      // the status bytes
    } src_t;

    typedef enum logic [2:0] {
        INSTR,      // receiving the opcode
        DECODE,     // f_8: decode the opcode stored at f_7
        ADDR,       // receiving the seed (PRBS opcodes)
        DUMMY_CYC,  // read: waiting for the data phase
        RD,         // read data: the next falling edge launches a cycle
        WR,         // write data
        SKIP        // unknown opcode: ignore the rest
    } phase_t;

    // what an opcode does (decoded at f_8, see DECODE below)
    typedef struct packed {
        phase_t phase;      // the phase after DECODE
        width_t width;
        logic   sdr;        // SDR data
        src_t   src;        // read data source
        logic   last_wr;    // a write the system side echoes
        logic   last_rd;    // a read of the transmit buffer
        logic   pchk;       // PRBS write: check the data
        logic   addr_rd;    // address phase, then a read
        logic   addr_dly;   // address phase: set input delay
    } dec_t;

    function automatic dec_t decode(input logic [7:0] opc);
        dec_t d = '{phase: SKIP, width: W1, sdr: 1'b0, src: S_TX, last_wr: 1'b0,
                    last_rd: 1'b0, pchk: 1'b0, addr_rd: 1'b0, addr_dly: 1'b0};
        // function; loopback and PRBS set neither last_wr nor last_rd (see
        // the top of this file)
        case (opc)
            OP_WRITE_1,   OP_WRITE_4,   OP_WRITE_8,
            OP_SWRITE_1,  OP_SWRITE_4,  OP_SWRITE_8:
                begin d.phase = WR; d.last_wr = 1'b1; end
            OP_LWRITE_1,  OP_LWRITE_4,  OP_LWRITE_8,
            OP_SLWRITE_1, OP_SLWRITE_4, OP_SLWRITE_8:
                d.phase = WR;
            OP_READ_1,    OP_READ_4,    OP_READ_8,
            OP_SREAD_1,   OP_SREAD_4,   OP_SREAD_8:
                begin d.phase = DUMMY_CYC; d.last_rd = 1'b1; end
            OP_LREAD_1,   OP_LREAD_4,   OP_LREAD_8,
            OP_SLREAD_1,  OP_SLREAD_4,  OP_SLREAD_8:
                begin d.phase = DUMMY_CYC; d.src = S_LOOP; end
            OP_PW_1,      OP_PW_4,      OP_PW_8,
            OP_SPW_1,     OP_SPW_4,     OP_SPW_8:
                begin d.phase = ADDR; d.pchk = 1'b1; end
            OP_PR_1,      OP_PR_4,      OP_PR_8,
            OP_SPR_1,     OP_SPR_4,     OP_SPR_8:
                begin d.phase = ADDR; d.addr_rd = 1'b1; d.src = S_PRBS; end
            OP_ST_1,      OP_ST_4,      OP_ST_8,
            OP_SST_1,     OP_SST_4,     OP_SST_8:
                begin d.phase = DUMMY_CYC; d.src = S_STAT; end
            OP_DLY:
                begin d.phase = ADDR; d.addr_dly = 1'b1; end
            default: ;      // SKIP
        endcase
        // data lines
        case (opc)
            OP_WRITE_4,   OP_READ_4,    OP_LWRITE_4,  OP_LREAD_4,
            OP_PW_4,      OP_PR_4,      OP_ST_4,
            OP_SWRITE_4,  OP_SREAD_4,   OP_SLWRITE_4, OP_SLREAD_4,
            OP_SPW_4,     OP_SPR_4,     OP_SST_4:
                d.width = W4;
            OP_WRITE_8,   OP_READ_8,    OP_LWRITE_8,  OP_LREAD_8,
            OP_PW_8,      OP_PR_8,      OP_ST_8,
            OP_SWRITE_8,  OP_SREAD_8,   OP_SLWRITE_8, OP_SLREAD_8,
            OP_SPW_8,     OP_SPR_8,     OP_SST_8:
                d.width = W8;
            default: ;      // W1
        endcase
        // SDR data
        case (opc)
            OP_SWRITE_1,  OP_SWRITE_4,  OP_SWRITE_8,
            OP_SREAD_1,   OP_SREAD_4,   OP_SREAD_8,
            OP_SLWRITE_1, OP_SLWRITE_4, OP_SLWRITE_8,
            OP_SLREAD_1,  OP_SLREAD_4,  OP_SLREAD_8,
            OP_SPW_1,     OP_SPW_4,     OP_SPW_8,
            OP_SPR_1,     OP_SPR_4,     OP_SPR_8,
            OP_SST_1,     OP_SST_4,     OP_SST_8:
                d.sdr = 1'b1;
            default: ;
        endcase
        return d;
    endfunction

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

    // ------------------------------------------------- input delay loading
    // dly_tap / dly_mask are set at f_39 of a 0xD0 transaction (SCK domain,
    // straight from the address bits; mask 0 = all lines is handled here)
    // and dly_req toggles. The toggle is synchronised to clk; once NCS is
    // high (CLK stopped, so dly_tap and dly_mask are stable) the IDELAYs of
    // the lines in dly_mask (or CLK, with dly_clk) load dly_tap. At
    // power-up the lines load IN_DELAY, CLK CLK_DELAY (VAR_LOAD ignores
    // IDELAY_VALUE), 255 clk cycles after the IDELAYCTRL reports RDY (the
    // MMCM that makes its reference clock can take up to ~100 us to lock).
    logic [4:0] dly_tap  = 5'(IN_DELAY);    // SCK domain
    logic [7:0] dly_mask = '0;              // as received, 0 = all lines
    logic       dly_clk  = 1'b0;
    logic       dly_req  = 1'b0;

    (* ASYNC_REG = "TRUE" *) logic [1:0] dly_req_sync = '0;
    (* ASYNC_REG = "TRUE" *) logic [1:0] rdy_sync     = '0;
    logic       dly_ack  = 1'b0;            // the last dly_req handled
    logic [8:0] dly_init = '0;              // power-up load at 255 (2.55 us after RDY)
    logic [7:0] dly_ld   = '0;              // load these lines' IDELAYs
    logic [4:0] dly_cin  = 5'(IN_DELAY);
    logic [4:0] dly_cout [8];               // tap per line, from the IDELAYs
    logic       ckd_ld   = 1'b0;            // load the CLK IDELAY
    logic [4:0] ckd_cin  = 5'(CLK_DELAY);
    logic [4:0] ckd_cout;

    always_ff @(posedge clk) begin
        dly_req_sync <= {dly_req_sync[0], dly_req};
        rdy_sync     <= {rdy_sync[0], idelay_rdy};
        dly_ld       <= '0;
        ckd_ld       <= 1'b0;
        if (!dly_init[8] && rdy_sync[1])
            dly_init <= dly_init + 9'd1;
        if (dly_init == 9'd255) begin
            dly_ld   <= '1;
            dly_cin  <= 5'(IN_DELAY);
            ckd_ld   <= 1'b1;
            ckd_cin  <= 5'(CLK_DELAY);
        end else if (dly_req_sync[1] != dly_ack && ncs_hi) begin
            dly_ack  <= dly_req_sync[1];
            if (dly_clk) begin
                ckd_ld  <= 1'b1;
                ckd_cin <= dly_tap;
            end else begin
                dly_ld  <= dly_mask == '0 ? 8'hff : dly_mask;
                dly_cin <= dly_tap;
            end
        end
    end

    // --------------------------------------------------------------- clocks
    logic sck_io, sck_fab;

    logic sck_dly;

    IDELAYE2 #(
        .IDELAY_TYPE("VAR_LOAD"), .IDELAY_VALUE(CLK_DELAY), .DELAY_SRC("IDATAIN"),
        .REFCLK_FREQUENCY(200.0), .HIGH_PERFORMANCE_MODE("TRUE"),
        .SIGNAL_PATTERN("CLOCK"), .CINVCTRL_SEL("FALSE"), .PIPE_SEL("FALSE")
    ) sck_idelay (
        .IDATAIN(sck), .DATAOUT(sck_dly), .DATAIN(1'b0),
        .C(clk), .CE(1'b0), .INC(1'b0), .LD(ckd_ld), .LDPIPEEN(1'b0),
        .REGRST(1'b0), .CINVCTRL(1'b0), .CNTVALUEIN(ckd_cin),
        .CNTVALUEOUT(ckd_cout)
    );

    BUFIO sck_bufio (.I(sck_dly), .O(sck_io));

    BUFR #(.BUFR_DIVIDE("BYPASS")) sck_bufr (
        .I(sck_dly), .O(sck_fab), .CE(1'b1), .CLR(1'b0)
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
    (* equivalent_register_removal = "no" *) logic [7:0] t_q = '1;   // tristate registers, 1 = high impedance

    for (genvar i = 0; i < 8; i++) begin : g_io
        IOBUF io_buf (.I(io_out[i]), .T(t_q[i]), .O(io_in[i]), .IO(io[i]));

        IDELAYE2 #(
            .IDELAY_TYPE("VAR_LOAD"), .IDELAY_VALUE(IN_DELAY), .DELAY_SRC("IDATAIN"),
            .REFCLK_FREQUENCY(200.0), .HIGH_PERFORMANCE_MODE("TRUE"),
            .SIGNAL_PATTERN("DATA"), .CINVCTRL_SEL("FALSE"), .PIPE_SEL("FALSE")
        ) in_dly (
            .IDATAIN(io_in[i]), .DATAOUT(io_dly[i]), .DATAIN(1'b0),
            .C(clk), .CE(1'b0), .INC(1'b0), .LD(dly_ld[i]), .LDPIPEEN(1'b0),
            .REGRST(1'b0), .CINVCTRL(1'b0), .CNTVALUEIN(dly_cin),
            .CNTVALUEOUT(dly_cout[i])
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
    (* equivalent_register_removal = "no" *) logic dqs_t = 1'b1;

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

    // The loop buffer: two LOOP_LEN / 2 x 8 block RAMs, even and odd bytes,
    // both ports on the falling edge of sck_fab. Block RAM was needed for
    // 4 KB (the receive buffer above is distributed RAM: 256 bytes, read
    // asynchronously). Unlike distributed RAM it reads synchronously and
    // has a longer setup time, so (see the SCK domain below):
    //  - writes go through a register first (lw_*: the bytes completed at
    //    f_(n+1) are written to the RAM at the next falling edge), so the
    //    half-cycle IDDR -> fabric path ends at a flip-flop, not at the RAM;
    //    the last write of a transaction is done at f_0 of the next one
    //    (CLK stops after the write; a loop read only reads from its last
    //    dummy cycle on, long after f_0);
    //  - reads use the address rd_addr gets at this edge (rd_addr_nx), so
    //    lq_even/lq_odd hold the bytes at rd_addr when they are loaded at
    //    the next edge. Not while a write is in progress or at f_0 (phase
    //    still WR then): no read and write of the same address at one edge.
    (* ram_style = "block" *) logic [7:0] lp_even [LOOP_LEN / 2];
    (* ram_style = "block" *) logic [7:0] lp_odd  [LOOP_LEN / 2];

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
    logic       sdr     = 1'b0;     // an SDR opcode: one transfer per cycle
    logic [2:0] ibit    = '0;       // instruction bits received
    logic [7:0] ishift  = '0;       // instruction bits so far; at f_8 the opcode
    logic [3:0] dcnt    = '0;       // dummy cycles left
    logic [2:0] sl      = '0;       // cycle within the byte (DTR 1 line: 0..3, SDR 4 lines: 0..1, SDR 1 line: 0..7)
    logic       wfirst  = 1'b0;     // PRBS write: f_40, nothing to process yet
    logic [7:0] d0_prev = '0;       // write: first transfer (SDR: the transfer) of the previous cycle
    logic [6:0] wsh     = '0;       // write, 1 or (SDR) 4 lines: bits of the current byte so far
    logic [7:0] rd_b0   = 8'hff;    // read: the byte(s) being sent
    logic [7:0] rd_b1   = 8'hff;
    logic [12:0] rd_addr = '0;      // read: the next byte to load (13 bits: the loop buffer wraps at 4096)
    src_t       src     = S_TX;     // read: where the data comes from
    logic       addr_rd = 1'b0;     // address phase: a read follows (else a write)
    logic       addr_dly = 1'b0;    // address phase: set input delay, no data
    logic [4:0] acnt    = '0;       // address bits received - 1
    logic [30:0] ashift = '0;       // address bits so far

    // PRBS state
    logic [31:0] lfsr      = SEED0;
    logic [31:0] last_seed = '0;    // status: the last seed received
    logic        lfsr_ld   = 1'b0;  // f_40: load the LFSR from last_seed
    logic        pchk      = 1'b0;  // PRBS write: check the incoming bytes
    logic        pw_pend   = 1'b0;  // a PRBS write is not counted yet
    // loop buffer write register (see the buffers above)
    logic          lw_even = 1'b0, lw_odd = 1'b0;
    logic [LA-2:0] lw_addr = '0;
    logic [7:0]    lw_d_even = '0, lw_d_odd = '0;
    logic [7:0]    lq_even, lq_odd;     // loop buffer read data: the bytes at rd_addr
    logic [12:0]   rx_cnt = '0;         // bytes written by this transaction (0..LOOP_LEN)
    // The incoming bytes are complete only half a period before the falling
    // edge that checks them (wb comes straight from the IDDRs), so that edge
    // only registers the compare (cq_*); the counters follow at the next
    // falling edge. For the last byte of a write that is f_0 of the next
    // transaction, and pw_xfers / pw_badx are updated at f_1.
    logic        cq_v      = 1'b0;  // cq_d0/cq_d1 hold a checked cycle
    logic [7:0]  cq_d0     = '0;    // received XOR expected, first byte
    logic [7:0]  cq_d1     = '0;    //   second byte (8 lines), else 0
    logic [15:0] pw_cnt    = '0;    // last PRBS write: bytes checked
    logic [15:0] pw_bad    = '0;    //   bad bytes
    logic [15:0] pw_first  = 16'hffff;  // first bad byte
    logic [7:0]  pw_bits   = '0;    //   bad bits
    logic [31:0] pw_xfers  = '0;    // PRBS writes counted
    logic [31:0] pw_badx   = '0;    //   with a bad byte

    logic [7:0] op;                 // the instruction bits, at f_7 all 8
    assign op = {ishift[6:0], in_r[0]};

    dec_t dec;                      // the opcode stored at f_7, decoded (used at f_8)
    assign dec = decode(ishift);

    logic [31:0] seed;              // the address, complete at f_39
    assign seed = {ashift, in_r[0]};

    logic [31:0] l8, l16;           // the LFSR 1 and 2 bytes on
    assign l8  = lfsr_step8(lfsr);
    assign l16 = lfsr_step8(l8);

    logic w2;                       // two bytes per cycle: 8-line DTR
    assign w2 = width == W8 && !sdr;

    logic last_sl;                  // this cycle completes a byte
    always_comb
        if (sdr)
            case (width)
                W8:      last_sl = 1'b1;
                W4:      last_sl = sl[0];
                default: last_sl = sl == 3'd7;
            endcase
        else
            last_sl = width != W1 || sl[1:0] == 2'd3;

    // status bytes, see the top of this file
    logic [7:0] stat [NSTAT];
    always_comb begin
        {stat[0], stat[1], stat[2], stat[3]}     = last_seed;
        {stat[4], stat[5]}                       = pw_cnt;
        {stat[6], stat[7]}                       = pw_bad;
        {stat[8], stat[9]}                       = pw_first;
        stat[10]                                 = pw_bits;
        stat[11]                                 = 8'h5A;
        {stat[12], stat[13], stat[14], stat[15]} = pw_xfers;
        {stat[16], stat[17], stat[18], stat[19]} = pw_badx;
        for (int i = 0; i < 8; i++)
            stat[20 + i] = {3'b0, dly_cout[i]};
        stat[28] = {3'b0, ckd_cout};
    end

    // read: the next byte(s) from the transmit buffer, 0xFF after tx_len,
    // for a loop read from the receive buffer, or the status bytes (PRBS
    // reads take theirs from the LFSR at the load below)
    logic [12:0] rd_next;
    logic [7:0] tx_b0, tx_b1;
    logic [7:0] lp_b0, lp_b1;
    logic [7:0] st_b0, st_b1;
    logic [7:0] src_b0, src_b1;
    assign rd_next = rd_addr + 13'd1;
    assign tx_b0 = rd_addr < 13'(tx_len)
                 ? (rd_addr[0] ? tx_odd[rd_addr[7:1]] : tx_even[rd_addr[7:1]]) : 8'hff;
    assign tx_b1 = rd_next < 13'(tx_len) ? tx_odd[rd_addr[7:1]] : 8'hff;   // w2: rd_addr is even
    assign lp_b0 = rd_addr[0] ? lq_odd : lq_even;
    assign lp_b1 = lq_odd;
    assign st_b0 = rd_addr < 13'(NSTAT) ? stat[rd_addr[4:0]] : 8'hff;
    assign st_b1 = rd_next < 13'(NSTAT) ? stat[rd_next[4:0]] : 8'hff;
    always_comb
        case (src)
            S_LOOP:  {src_b0, src_b1} = {lp_b0, lp_b1};
            S_STAT:  {src_b0, src_b1} = {st_b0, st_b1};
            S_PRBS:  {src_b0, src_b1} = {lfsr[7:0], l8[7:0]};
            default: {src_b0, src_b1} = {tx_b0, tx_b1};
        endcase

    // read: load the next byte(s) at this edge (the cycle launched at the
    // next falling edge is the first to use them)
    logic dummy_last;               // read: the last dummy cycle
    assign dummy_last = phase == DUMMY_CYC && dcnt == 4'd1;
    logic load;
    assign load = dummy_last || (phase == RD && last_sl);

    // rd_addr after this edge (the loop buffer reads there, see above)
    // Vivado DRC REQP-1840 (RAMB18 async control check) flags the loop
    // buffer read address because `fresh` has an asynchronous set. Harmless:
    // NCS only sets `fresh` with CLK stopped (see alchitry.xdc), its release
    // is synchronous (f_0), and these are read-port pins (writes use lw_addr),
    // so a read nobody uses yet is the worst case, never the RAM contents.
    logic [12:0] rd_addr_nx;
    assign rd_addr_nx = fresh ? 13'd0 : load ? rd_addr + (w2 ? 13'd2 : 13'd1) : rd_addr;

    // write: the two transfers of the previous cycle (SDR: only wa)
    logic [7:0] wa, wb;
    assign wa = d0_prev;
    assign wb = in_f;

    // write: the byte(s) completed by this cycle
    logic       rx_we;
    logic       we_even, we_odd;    // receive buffer
    logic       le_even, le_odd;    // loop buffer
    logic [7:0] wd_even, wd_odd;
    always_comb begin
        if (sdr)
            case (width)
                W8:      {wd_even, wd_odd} = {2{wa}};
                W4:      {wd_even, wd_odd} = {2{wsh[3:0], wa[3:0]}};
                default: {wd_even, wd_odd} = {2{wsh, wa[0]}};
            endcase
        else
            case (width)
                W8:      {wd_even, wd_odd} = {wa, wb};
                W4:      {wd_even, wd_odd} = {2{wa[3:0], wb[3:0]}};
                default: {wd_even, wd_odd} = {2{wsh[5:0], wa[0], wb[0]}};
            endcase
        // w2 writes both banks every cycle; the others alternate on
        // rx_cnt[0]. The loop buffer takes LOOP_LEN bytes, the receive
        // buffer 256.
        le_even = rx_we && (w2 || !rx_cnt[0]);
        le_odd  = rx_we && (w2 ||  rx_cnt[0]);
        we_even = le_even && rx_cnt[12:8] == '0;
        we_odd  = le_odd  && rx_cnt[12:8] == '0;
    end

    logic byte_done;                // write: this cycle completes byte(s)
    assign byte_done = !fresh && phase == WR && !wfirst && last_sl;
    assign rx_we = byte_done && !rx_cnt[LA];
    assign rx_count = rx_cnt[12:8] != '0 ? 9'd256 : rx_cnt[8:0];

    // PRBS write: compare with the LFSR (one byte: wd_even = wd_odd; w2: two
    // bytes). bad0/bad1 are from the registered compare.
    logic [7:0] diff0, diff1;
    logic       bad0, bad1;
    assign diff0 = wd_even ^ lfsr[7:0];
    assign diff1 = w2 ? wd_odd ^ l8[7:0] : 8'h00;
    assign bad0  = |cq_d0;
    assign bad1  = |cq_d1;

    always_ff @(negedge sck_fab) begin
        if (we_even) rx_even[rx_cnt[7:1]] <= wd_even;
        if (we_odd)  rx_odd [rx_cnt[7:1]] <= wd_odd;
    end

    // loop buffer: register the write, write the RAM one edge later; read
    // at rd_addr_nx (see the buffers above). lw_* is 0 at f_0 (rx_we is),
    // so f_0 does the last write of the previous transaction and no new one.
    always_ff @(negedge sck_fab) begin
        lw_even   <= le_even;
        lw_odd    <= le_odd;
        lw_addr   <= rx_cnt[LA-1:1];
        lw_d_even <= wd_even;
        lw_d_odd  <= wd_odd;
        if (lw_even) lp_even[lw_addr] <= lw_d_even;
        if (lw_odd)  lp_odd [lw_addr] <= lw_d_odd;
        if (phase != WR) begin
            lq_even <= lp_even[rd_addr_nx[LA-1:1]];
            lq_odd  <= lp_odd [rd_addr_nx[LA-1:1]];
        end
    end

    // Strobes for the blocks below that run beside the phase machine
    logic seed_done;                // f_39 of an address phase: the seed is complete
    logic pw_start;                 // f_39 of a PRBS write: new statistics
    logic pw_close;                 // f_1: count the PRBS write that ended before this transaction
    assign seed_done = !fresh && phase == ADDR && acnt == 5'd31;
    assign pw_start  = seed_done && !addr_rd && !addr_dly;
    assign pw_close  = !fresh && phase == INSTR && ibit == 3'd1 && pw_pend;

    // phase machine
    always_ff @(negedge sck_fab) begin
        d0_prev <= in_r;
        if (fresh) begin
            // f_0: instruction bit 7
            phase    <= INSTR;
            ibit     <= 3'd1;
            ishift   <= {7'b0, in_r[0]};
            lfsr_ld  <= 1'b0;
            rx_cnt   <= '0;
            last_rd  <= 1'b0;
            last_wr  <= 1'b0;
        end else begin
            lfsr_ld <= 1'b0;    // set for one edge, at f_39 (the LFSR loads at f_40)
            case (phase)
                INSTR: begin
                    // at f_7 this stores the whole opcode: decoded at f_8,
                    // a full period later (see the top of this file)
                    ishift <= op;
                    ibit   <= ibit + 3'd1;
                    sl     <= '0;
                    if (ibit == 3'd7)
                        phase <= DECODE;
                end
                DECODE: begin
                    // f_8. Address bit 31 was sampled at c_8: keep it, an
                    // address phase continues from bit 30 at f_9.
                    ashift <= seed[30:0];
                    acnt   <= 5'd1;
                    // a write's first data cycle (8) is processed at f_9
                    wfirst <= 1'b0;
                    // f_8 is the first dummy cycle: DUMMY - 2 left from f_9
                    dcnt   <= 4'(DUMMY - 2);
                    dbg_op <= ishift;   // DEBUG
                    // last_wr / last_rd were cleared at f_0
                    phase    <= dec.phase;
                    width    <= dec.width;
                    sdr      <= dec.sdr;
                    src      <= dec.src;
                    last_wr  <= dec.last_wr;
                    last_rd  <= dec.last_rd;
                    pchk     <= dec.pchk;
                    addr_rd  <= dec.addr_rd;
                    addr_dly <= dec.addr_dly;
                end
                ADDR: begin
                    ashift <= seed[30:0];
                    acnt   <= acnt + 5'd1;
                    if (seed_done) begin
                        // f_39: the seed is complete. It is only stored
                        // here (a full period before it is used, see the
                        // top of this file); sl still has INSTR's value.
                        // f_40 is the first dummy cycle (read) or has no
                        // data to process (write).
                        dcnt   <= 4'(DUMMY - 1);
                        wfirst <= 1'b1;
                        if (addr_dly) begin
                            // set input delay: loaded once NCS is high
                            phase    <= SKIP;
                            dly_tap  <= seed[12:8];
                            dly_mask <= seed[23:16];
                            dly_clk  <= seed[24];
                            dly_req  <= ~dly_req;
                        end else begin
                            last_seed <= seed;
                            lfsr_ld   <= 1'b1;
                            phase     <= addr_rd ? DUMMY_CYC : WR;
                        end
                    end
                end
                DUMMY_CYC: begin
                    dcnt <= dcnt - 4'd1;
                    if (dummy_last)
                        phase <= RD;
                end
                RD:
                    sl <= last_sl ? 3'd0 : sl + 3'd1;
                WR:
                    if (wfirst)
                        wfirst <= 1'b0;
                    else begin
                        if (!sdr)
                            wsh <= {wsh[4:0], wa[0], wb[0]};
                        else if (width == W4)
                            wsh <= {wsh[2:0], wa[3:0]};
                        else
                            wsh <= {wsh[5:0], wa[0]};
                        sl  <= last_sl ? 3'd0 : sl + 3'd1;
                        if (rx_we)
                            rx_cnt <= rx_cnt + (w2 ? 13'd2 : 13'd1);
                    end
                default: ;  // SKIP
            endcase
        end
    end

    // read data: load the next byte(s) (see load above)
    always_ff @(negedge sck_fab) begin
        if (!fresh && load) begin
            rd_b0 <= src_b0;
            rd_b1 <= src_b1;
        end
        rd_addr <= rd_addr_nx;  // 0 at f_0
    end

    // LFSR: loaded from the seed at f_40, then one step per byte a PRBS
    // write checks or a PRBS read loads. At most one of these at an edge
    // (f_40 has no write data yet, a read's first load comes later).
    always_ff @(negedge sck_fab)
        if (!fresh) begin
            if (lfsr_ld)
                lfsr <= last_seed == '0 ? SEED0 : last_seed;
            if (pchk && byte_done)
                lfsr <= w2 ? l16 : l8;
            if (load && src == S_PRBS)
                lfsr <= w2 ? l16 : l8;
        end

    // PRBS write statistics
    always_ff @(negedge sck_fab) begin
        // f_1: count the PRBS write that ended before this transaction (its
        // last byte was counted at f_0)
        if (pw_close) begin
            pw_pend  <= 1'b0;
            pw_xfers <= pw_xfers + 32'd1;
            if (pw_bad != '0)
                pw_badx <= pw_badx + 32'd1;
        end
        // f_39: a PRBS write starts
        if (pw_start) begin
            pw_pend  <= 1'b1;
            pw_cnt   <= '0;
            pw_bad   <= '0;
            pw_first <= 16'hffff;
            pw_bits  <= '0;
        end

        // check, stage 1: register the compare (byte_done is 0 at f_0)
        cq_v  <= pchk && byte_done;
        cq_d0 <= diff0;
        cq_d1 <= diff1;

        // stage 2, one falling edge later (also at f_0). width and sdr are
        // still those of the write: they only change at f_8.
        if (cq_v) begin
            pw_cnt  <= pw_cnt + (w2 ? 16'd2 : 16'd1);
            pw_bad  <= pw_bad + 16'(bad0) + 16'(bad1);
            pw_bits <= pw_bits | cq_d0 | cq_d1;
            if (pw_first == 16'hffff) begin
                if (bad0)
                    pw_first <= pw_cnt;
                else if (bad1)
                    pw_first <= pw_cnt + 16'd1;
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

    // SDR: the same value from both edges, so it stays for the whole cycle.
    always_comb begin
        out_a = 8'hff;
        out_b = 8'hff;
        oe_d  = 8'h00;
        case (width)
            W8: begin
                out_a = rd_b0;
                out_b = sdr ? rd_b0 : rd_b1;
                oe_d  = 8'hff;
            end
            W4: begin
                if (sdr) begin
                    out_a[3:0] = sl[0] ? rd_b0[3:0] : rd_b0[7:4];
                    out_b[3:0] = out_a[3:0];
                end else begin
                    out_a[3:0] = rd_b0[7:4];
                    out_b[3:0] = rd_b0[3:0];
                end
                oe_d = 8'h0f;
            end
            default: begin
                if (sdr) begin
                    out_a[1] = rd_b0[~sl];              // bits 7..0
                    out_b[1] = out_a[1];
                end else begin
                    out_a[1] = rd_b0[{~sl[1:0], 1'b1}]; // bits 7, 5, 3, 1
                    out_b[1] = rd_b0[{~sl[1:0], 1'b0}]; // bits 6, 4, 2, 0
                end
                oe_d = 8'h02;
            end
        endcase
        // The preamble cycle sends all ones: rd_b0/rd_b1 are only loaded at
        // this edge and still hold the last bytes of the previous read. With
        // those stale bytes the start of the read depended on the previous
        // transfer (80 MHz y83: byte 0 FD read as FF when the previous read
        // ended with IO1 = 1, 0; seed 1 transfer 85939).
        if (dummy_last) begin
            out_a = 8'hff;
            out_b = 8'hff;
        end
        if (!drive)
            oe_d = 8'h00;
    end

    // ------------------------------------------------------ LED phases
    // command: NCS low and the opcode not decoded yet (f_0 still has the
    // previous transaction's phase, hence fresh); read includes the dummy
    // cycles. After the last cycle CLK stops and phase keeps its value until
    // NCS goes high (fresh): the transaction is still on until then.
    assign dbg_phase[0] = !ncs && (fresh || phase == INSTR || phase == DECODE);
    assign dbg_phase[1] = !fresh && phase == ADDR;
    assign dbg_phase[2] = !fresh && (phase == DUMMY_CYC || phase == RD);
    assign dbg_phase[3] = !fresh && phase == WR;

    assign dqs_oe_d = drive;
    assign dqs_a    = !fresh && phase == RD;
    assign dqs_b    = 1'b0;

    // ------------------------------------------------------ assertions
    // Simulation only (Vivado synthesis defines SYNTHESIS).
`ifndef SYNTHESIS
    // NCS high: no pin driven
    a_hiz: assert property (@(posedge clk) ncs_end |-> t_q == '1 && dqs_t)
        else $error("pins driven with NCS high: t_q %b dqs_t %b", t_q, dqs_t);
    // the loop buffer counter never passes its size
    a_rxcnt: assert property (@(negedge sck_fab) rx_cnt <= 13'(LOOP_LEN))
        else $error("rx_cnt %0d > LOOP_LEN", rx_cnt);
    // within a transaction a data phase only ends with NCS (!fresh: not at
    // f_0, where phase still has the previous transaction's value)
    a_wr: assert property (@(negedge sck_fab)
                           !fresh && phase == WR |=> phase == WR)
        else $error("left WR within a transaction");
    a_rd: assert property (@(negedge sck_fab)
                           !fresh && phase == RD |=> phase == RD)
        else $error("left RD within a transaction");
    a_skip: assert property (@(negedge sck_fab)
                             !fresh && phase == SKIP |=> phase == SKIP)
        else $error("left SKIP within a transaction");
    a_dummy: assert property (@(negedge sck_fab)
                              !fresh && phase == DUMMY_CYC |=> phase inside {DUMMY_CYC, RD})
        else $error("left DUMMY_CYC for %0d", phase);
    // only reads drive the bus
    a_drive: assert property (@(negedge sck_fab) oe_d != '0 |-> phase inside {DUMMY_CYC, RD})
        else $error("oe_d %b in phase %0d", oe_d, phase);
`endif

endmodule

`default_nettype wire
