// overlay_core.v - Papilio overlay renderer
//
// Draws two optional overlays over an RGB888 pixel stream:
//   * Status strip (top right): activity dot, 24-character status line,
//     progress bar, error code. Modes: 0 Off, 1 On activity, 2 Always.
//   * Debug panel (top left): 3 text lines, 16 labelled debug bits,
//     frame counter and read/write activity counts. Modes: 0 Off, 1 On.
//
// The stream passes through with a fixed latency of LATENCY (4) pixel
// clocks on every signal, sync included. x/y are counted from DE and VS,
// so any sync polarity works.
//
// Two clock domains:
//   hclk - host side (Wishbone clock in libraries, core clock in cores):
//          controls, activity inputs, text writes, LED output.
//   pclk - pixel clock of the video stream.
// Multi-bit controls cross with a request/acknowledge handshake and are
// sampled once per frame; counters cross the domains in Gray code.
//
// Text buffer (256 bytes, 160 used), byte addresses:
//   0x00-0x1F status line (24 characters shown)
//   0x20-0x3F debug line 0, 0x40-0x5F line 1, 0x60-0x7F line 2
//   0x80-0x9F labels for debug bits 0-15, two characters each
// It is written as 32-bit words with byte enables (txt_we per byte lane).
//
// Portable Verilog with inferred memories only: builds with Gowin EDA and
// with Yosys / nextpnr-himbaechel / Apicula.
//
// SPDX-License-Identifier: MIT

module overlay_core #(
    parameter SCALE_SHIFT   = 1,          // glyph scale = 1 << SCALE_SHIFT (0, 1 or 2)
    parameter HOLD_FRAMES   = 120,        // "On activity" stays visible this many frames
    parameter LED_HOLD_CLKS = 1350000,    // activity stretch, 50 ms at 27 MHz hclk
    parameter FONT_FILE     = "overlay_font.hex",
    parameter X_BITS        = 12,         // enough for 4095 pixels per line / lines
    // Size knobs for cores that are short of logic. The panel still shows 8 / 4 hex digits;
    // the counters wrap at 2^FRAME_BITS / 2^COUNT_BITS and the upper digits read 0.
    parameter FRAME_BITS    = 32,         // frame counter width, 1-32
    parameter COUNT_BITS    = 16          // RD / WR counter width, 1-16
) (
    // ---------------- host side ----------------
    input  wire        hclk,
    input  wire        hrst,
    input  wire [1:0]  status_mode,       // 0 Off, 1 On activity, 2 Always
    input  wire        debug_on,
    input  wire        act,               // any activity (level or pulse)
    input  wire        act_wr,            // write activity (level or pulse)
    input  wire        saved,             // pulse when a save completed
    input  wire [7:0]  progress,          // 0 = no bar, 1-255 = bar length
    input  wire [7:0]  error_code,        // 0 = no error
    input  wire [15:0] debug_bits,
    input  wire [3:0]  txt_we,            // byte enables
    input  wire [5:0]  txt_waddr,         // word address (byte address >> 2)
    input  wire [31:0] txt_wdata,
    output wire        led_activity,      // high while active and LED_HOLD_CLKS after
    output wire [31:0] frame_count,       // frames seen, in the hclk domain

    // ---------------- pixel side ----------------
    input  wire        pclk,
    input  wire [7:0]  in_r,
    input  wire [7:0]  in_g,
    input  wire [7:0]  in_b,
    input  wire        in_de,
    input  wire        in_hs,
    input  wire        in_vs,
    output reg  [7:0]  out_r,
    output reg  [7:0]  out_g,
    output reg  [7:0]  out_b,
    output reg         out_de,
    output reg         out_hs,
    output reg         out_vs
);

    localparam LATENCY = 4;
    localparam CS      = 3 + SCALE_SHIFT;     // log2 of cell size
    localparam CW      = 1 << CS;             // cell width/height in pixels
    localparam FB      = (HOLD_FRAMES < 2)   ? 1 : $clog2(HOLD_FRAMES + 1);

    // Geometry
    localparam DX0 = 8;                       // debug panel text origin
    localparam DY0 = 8;
    localparam DCOLS = 32;
    localparam DROWS = 5;
    localparam SCELLS = 25;                   // dot + 24 characters
    localparam SY0_TOP   = 8;
    localparam SY0_BELOW = DY0 + DROWS*CW + 12;   // under the debug panel
    localparam SIDE_W    = DX0 + DCOLS*CW + 4 + 8 + SCELLS*CW + 8 + 4;  // both side by side

    // =====================================================================
    // Host side: activity stretch, LED, read/write counters
    // =====================================================================
    // One shared prescaler: the stretch counters count 16 ticks of
    // LED_HOLD_CLKS/16 clocks, so three stretches cost one wide counter.
    localparam TICK = (LED_HOLD_CLKS / 16 < 1) ? 1 : LED_HOLD_CLKS / 16;
    localparam TB   = (TICK < 2) ? 1 : $clog2(TICK);
    reg [TB-1:0] pre = 0;
    wire         tick = (pre == 0);
    reg [4:0]    act_cnt = 0, wr_cnt = 0, sv_cnt = 0;
    reg          act_d = 1'b0, wr_d = 1'b0;
    reg [15:0]   rd_n = 16'd0, wr_n = 16'd0;
    reg [15:0]   rd_g = 16'd0, wr_g = 16'd0;

    always @(posedge hclk) begin
        if (hrst) begin
            pre <= 0;
            act_cnt <= 0; wr_cnt <= 0; sv_cnt <= 0;
            act_d <= 1'b0; wr_d <= 1'b0;
            rd_n <= 16'd0; wr_n <= 16'd0;
            rd_g <= 16'd0; wr_g <= 16'd0;
        end else begin
            pre <= tick ? TICK[TB-1:0] - 1'b1 : pre - 1'b1;
            act_d <= act;
            wr_d  <= act_wr;

            if (act | act_wr)              act_cnt <= 5'd16;
            else if (tick && act_cnt != 0) act_cnt <= act_cnt - 1'b1;
            if (act_wr)                    wr_cnt  <= 5'd16;
            else if (tick && wr_cnt != 0)  wr_cnt  <= wr_cnt - 1'b1;
            if (saved)                     sv_cnt  <= 5'd16;
            else if (tick && sv_cnt != 0)  sv_cnt  <= sv_cnt - 1'b1;

            if (act & ~act_d & ~act_wr) rd_n[COUNT_BITS-1:0] <= rd_n[COUNT_BITS-1:0] + 1'b1;
            if (act_wr & ~wr_d)         wr_n[COUNT_BITS-1:0] <= wr_n[COUNT_BITS-1:0] + 1'b1;

            rd_g <= rd_n ^ (rd_n >> 1);
            wr_g <= wr_n ^ (wr_n >> 1);
        end
    end

    wire act_recent = (act_cnt != 0);
    wire wr_recent  = (wr_cnt  != 0);
    wire sv_recent  = (sv_cnt  != 0);
    assign led_activity = act_recent;

    // =====================================================================
    // Text buffer: four byte lanes, written in hclk, read in pclk
    // =====================================================================
    reg [7:0] lane0 [0:63];
    reg [7:0] lane1 [0:63];
    reg [7:0] lane2 [0:63];
    reg [7:0] lane3 [0:63];

    integer ii;
    initial begin
        for (ii = 0; ii < 64; ii = ii + 1) begin
            lane0[ii] = 8'h20; lane1[ii] = 8'h20; lane2[ii] = 8'h20; lane3[ii] = 8'h20;
        end
    end

    always @(posedge hclk) begin
        if (txt_we[0]) lane0[txt_waddr] <= txt_wdata[7:0];
        if (txt_we[1]) lane1[txt_waddr] <= txt_wdata[15:8];
        if (txt_we[2]) lane2[txt_waddr] <= txt_wdata[23:16];
        if (txt_we[3]) lane3[txt_waddr] <= txt_wdata[31:24];
    end

    // Font ROM: 128 code points x 8 rows
    reg [7:0] font [0:1023];
    initial $readmemh(FONT_FILE, font);

    // =====================================================================
    // Clock domain crossing into pclk
    // =====================================================================
    // Multi-bit controls cross with a request/acknowledge handshake: the
    // host takes a snapshot, toggles req and holds the snapshot until the
    // pixel side has copied it and toggled ack back. So every bit of a
    // value arrives from the same snapshot.
    localparam SYNC_W = 2 + 1 + 8 + 8 + 16 + 3;
    wire [SYNC_W-1:0] h_bus = {status_mode, debug_on, progress, error_code, debug_bits,
                               act_recent, wr_recent, sv_recent};
    reg  [SYNC_W-1:0] h_snap = 0;
    reg               h_req = 1'b0, h_ack1 = 1'b0, h_ack2 = 1'b0;
    reg               p_ack = 1'b0, p_req1 = 1'b0, p_req2 = 1'b0, p_req3 = 1'b0;
    reg  [SYNC_W-1:0] s2 = 0;

    always @(posedge hclk) begin
        h_ack1 <= p_ack;
        h_ack2 <= h_ack1;
        if (h_req == h_ack2) begin     // previous snapshot delivered
            h_snap <= h_bus;
            h_req  <= ~h_req;
        end
    end

    always @(posedge pclk) begin
        p_req1 <= h_req;
        p_req2 <= p_req1;
        p_req3 <= p_req2;
        if (p_req2 != p_req3) begin    // new snapshot is stable: copy it
            s2    <= h_snap;
            p_ack <= p_req2;
        end
    end

    // Counters are in Gray code, so plain two-flop synchronisers are safe
    reg  [15:0] rdg1 = 0, rdg2 = 0, wrg1 = 0, wrg2 = 0;
    always @(posedge pclk) begin
        rdg1 <= rd_g; rdg2 <= rdg1;
        wrg1 <= wr_g; wrg2 <= wrg1;
    end
    wire [1:0]  s_mode = s2[SYNC_W-1 -: 2];
    wire        s_dbg  = s2[SYNC_W-3];
    wire [7:0]  s_prog = s2[SYNC_W-4 -: 8];
    wire [7:0]  s_err  = s2[SYNC_W-12 -: 8];
    wire [15:0] s_bits = s2[SYNC_W-20 -: 16];
    wire        s_act  = s2[2];
    wire        s_wr   = s2[1];
    wire        s_sv   = s2[0];

    function [15:0] g2b16;
        input [15:0] g;
        integer k;
        begin
            g2b16[15] = g[15];
            for (k = 14; k >= 0; k = k - 1) g2b16[k] = g2b16[k+1] ^ g[k];
        end
    endfunction

    function [31:0] g2b32;
        input [31:0] g;
        integer k;
        begin
            g2b32[31] = g[31];
            for (k = 30; k >= 0; k = k - 1) g2b32[k] = g2b32[k+1] ^ g[k];
        end
    endfunction

    function [7:0] hexchar;
        input [3:0] n;
        begin
            hexchar = (n < 4'd10) ? (8'h30 + {4'd0, n}) : (8'h37 + {4'd0, n});
        end
    endfunction

    // =====================================================================
    // Stage p0: register the input and count x/y
    // =====================================================================
    reg [7:0]  r0 = 0, g0 = 0, b0 = 0;
    reg        de0 = 0, hs0 = 0, vs0 = 0;
    reg [X_BITS-1:0] x0 = 0, y0 = 0;
    reg [X_BITS-1:0] line_w = 1280;
    wire       frame_start = in_vs & ~vs0;

    always @(posedge pclk) begin
        r0 <= in_r; g0 <= in_g; b0 <= in_b;
        de0 <= in_de; hs0 <= in_hs; vs0 <= in_vs;
        if (in_de & ~de0) x0 <= 0;
        else              x0 <= x0 + 1'b1;
        if (frame_start)          y0 <= 0;
        else if (de0 & ~in_de)    y0 <= y0 + 1'b1;
        if (de0 & ~in_de)         line_w <= x0 + 1'b1;
    end

    // Per-frame state, updated at frame start
    reg [1:0]  f_mode = 0;
    reg        f_dbg = 0;
    reg [7:0]  f_prog = 0, f_err = 0;
    reg [15:0] f_bits = 0, f_rd = 0, f_wr = 0;
    reg        f_act = 0, f_wrc = 0, f_saved = 0;
    reg [FB-1:0] hold = 0;
    reg [31:0] fr_n = 0, fr_g = 0;

    always @(posedge pclk) begin
        if (frame_start) begin
            f_mode <= s_mode;
            f_dbg  <= s_dbg;
            f_prog <= s_prog;
            f_err  <= s_err;
            f_bits <= s_bits;
            f_act  <= s_act;
            f_wrc  <= s_wr;
            f_rd   <= g2b16(rdg2);
            f_wr   <= g2b16(wrg2);
            if (s_act | s_sv)    hold <= HOLD_FRAMES[FB-1:0];
            else if (hold != 0)  hold <= hold - 1'b1;
            if (s_sv)                        f_saved <= 1'b1;
            else if (s_act || hold <= 1)     f_saved <= 1'b0;
            fr_n[FRAME_BITS-1:0] <= fr_n[FRAME_BITS-1:0] + 1'b1;
        end
    end

    // Frame counter back to the host domain (Gray code, one clock behind)
    always @(posedge pclk) fr_g <= fr_n ^ (fr_n >> 1);
    reg [31:0] frg1 = 0, frg2 = 0;
    always @(posedge hclk) begin
        frg1 <= fr_g;
        frg2 <= frg1;
    end
    assign frame_count = g2b32(frg2);

    wire st_vis = (f_mode == 2'd2) ||
                  (f_mode == 2'd1 && (hold != 0 || f_prog != 0)) ||
                  (f_mode != 2'd0 && f_err != 0);
    wire dbg_vis = f_dbg;
    // On narrow pictures (cores at 720 or 640 wide) the strip moves under the panel
    wire [X_BITS-1:0] SY0 = (dbg_vis && line_w < SIDE_W) ? SY0_BELOW[X_BITS-1:0] : SY0_TOP[X_BITS-1:0];

    // =====================================================================
    // Stage p0 -> p1: work out what each pixel shows
    // =====================================================================
    localparam SRC_NONE = 2'd0, SRC_BUF = 2'd1, SRC_LIT = 2'd2, SRC_DOT = 2'd3;

    // Debug panel geometry
    wire [X_BITS:0] dxs = {1'b0, x0} - DX0;
    wire [X_BITS:0] dys = {1'b0, y0} - DY0;
    wire in_dtext = (x0 >= DX0) && (x0 < DX0 + DCOLS*CW) &&
                    (y0 >= DY0) && (y0 < DY0 + DROWS*CW);
    wire in_dbg   = (x0 >= DX0 - 4) && (x0 < DX0 + DCOLS*CW + 4) &&
                    (y0 >= DY0 - 4) && (y0 < DY0 + DROWS*CW + 4);
    wire [4:0] dcol = dxs[CS+4:CS];
    wire [2:0] drow = dys[CS+2:CS];
    wire [2:0] dgx  = dxs[CS-1:SCALE_SHIFT];
    wire [2:0] dgy  = dys[CS-1:SCALE_SHIFT];
    wire [3:0] dbit = dcol[4:1];
    wire       dgap = dcol[0] && (dxs[CS-1:0] >= CW - (CW / 4));   // gap after each label pair

    // Status strip geometry
    // Strip origin; on pictures narrower than the strip it starts at 0 and is clipped
    wire            st_fits = ({1'b0, line_w} >= SCELLS*CW + 8);
    wire [X_BITS:0] sx0  = st_fits ? ({1'b0, line_w} - (SCELLS*CW + 8)) : {(X_BITS+1){1'b0}};
    wire [X_BITS:0] sxs  = {1'b0, x0} - sx0;
    wire [X_BITS:0] sys_ = {1'b0, y0} - SY0;
    wire in_stext = ({1'b0, x0} >= sx0) && ({1'b0, x0} < sx0 + SCELLS*CW) &&
                    (y0 >= SY0) && (y0 < SY0 + CW);
    wire in_st    = ({1'b0, x0} + 4 >= sx0) && ({1'b0, x0} < sx0 + SCELLS*CW + 4) &&
                    (y0 >= SY0 - 4) && (y0 < SY0 + CW + 4);
    wire [4:0] scol = sxs[CS+4:CS];
    wire [2:0] sgx  = sxs[CS-1:SCALE_SHIFT];
    wire [2:0] sgy  = sys_[CS-1:SCALE_SHIFT];
    // f_prog * 25 * CW without a multiplier: (p*16 + p*8 + p) << CS
    wire [12:0] prog25 = {f_prog, 4'b0} + {1'b0, f_prog, 3'b0} + {5'b0, f_prog};
    wire [X_BITS+8:0] bar_len = {{(X_BITS-4){1'b0}}, prog25} << CS;
    wire in_bar = (f_prog != 0) && ({1'b0, x0} >= sx0) &&
                  (sxs < bar_len[X_BITS+8:8]) &&
                  (y0 >= SY0 + CW + 1) && (y0 < SY0 + CW + 3);

    reg [1:0] src_c;
    reg [7:0] baddr_c, lit_c;
    reg [2:0] gx_c, gy_c;
    reg       bitcell_c, bitval_c, gap_c;

    always @* begin
        src_c = SRC_NONE; baddr_c = 8'd0; lit_c = 8'h20;
        gx_c = 3'd0; gy_c = 3'd0; bitcell_c = 1'b0; bitval_c = 1'b0; gap_c = 1'b0;
        if (dbg_vis && in_dtext) begin
            gx_c = dgx; gy_c = dgy;
            case (drow)
                3'd0, 3'd1, 3'd2: begin
                    src_c = SRC_BUF;
                    baddr_c = {1'b0, drow[1:0] + 2'd1, dcol};   // 0x20 + row*32 + col
                end
                3'd3: begin
                    src_c = SRC_BUF;
                    baddr_c = {3'b100, dbit, dcol[0]};          // 0x80 + bit*2 + half
                    bitcell_c = ~dgap;
                    gap_c = dgap;
                    if (dgap) src_c = SRC_NONE;
                    bitval_c = f_bits[dbit];
                end
                default: begin   // line 4: "FRM xxxxxxxx RD xxxx WR xxxx"
                    src_c = SRC_LIT;
                    case (dcol)
                        5'd0:  lit_c = "F";
                        5'd1:  lit_c = "R";
                        5'd2:  lit_c = "M";
                        5'd4:  lit_c = hexchar(fr_n[31:28]);
                        5'd5:  lit_c = hexchar(fr_n[27:24]);
                        5'd6:  lit_c = hexchar(fr_n[23:20]);
                        5'd7:  lit_c = hexchar(fr_n[19:16]);
                        5'd8:  lit_c = hexchar(fr_n[15:12]);
                        5'd9:  lit_c = hexchar(fr_n[11:8]);
                        5'd10: lit_c = hexchar(fr_n[7:4]);
                        5'd11: lit_c = hexchar(fr_n[3:0]);
                        5'd13: lit_c = "R";
                        5'd14: lit_c = "D";
                        5'd16: lit_c = hexchar(f_rd[15:12]);
                        5'd17: lit_c = hexchar(f_rd[11:8]);
                        5'd18: lit_c = hexchar(f_rd[7:4]);
                        5'd19: lit_c = hexchar(f_rd[3:0]);
                        5'd21: lit_c = "W";
                        5'd22: lit_c = "R";
                        5'd24: lit_c = hexchar(f_wr[15:12]);
                        5'd25: lit_c = hexchar(f_wr[11:8]);
                        5'd26: lit_c = hexchar(f_wr[7:4]);
                        5'd27: lit_c = hexchar(f_wr[3:0]);
                        default: lit_c = 8'h20;
                    endcase
                end
            endcase
        end else if (st_vis && in_stext) begin
            gx_c = sgx; gy_c = sgy;
            if (scol == 5'd0) begin
                src_c = SRC_DOT;
            end else if (f_err != 0 && scol <= 5'd4) begin
                src_c = SRC_LIT;
                case (scol)
                    5'd1: lit_c = "E";
                    5'd2: lit_c = hexchar(f_err[7:4]);
                    5'd3: lit_c = hexchar(f_err[3:0]);
                    default: lit_c = 8'h20;
                endcase
            end else begin
                src_c = SRC_BUF;
                baddr_c = (f_err != 0) ? {3'b000, scol - 5'd5} : {3'b000, scol - 5'd1};
            end
        end
    end

    // Stage p1
    reg [7:0]  r1 = 0, g1 = 0, b1 = 0;
    reg        de1 = 0, hs1 = 0, vs1 = 0;
    reg [1:0]  src1 = 0, lane1s = 0;
    reg [7:0]  lit1 = 0;
    reg [2:0]  gx1 = 0, gy1 = 0;
    reg        dbg_bg1 = 0, st_bg1 = 0, bar1 = 0, bitcell1 = 0, bitval1 = 0, gap1 = 0, dith1 = 0;
    reg [31:0] word1 = 0;

    always @(posedge pclk) begin
        r1 <= r0; g1 <= g0; b1 <= b0;
        de1 <= de0; hs1 <= hs0; vs1 <= vs0;
        src1 <= src_c; lit1 <= lit_c; lane1s <= baddr_c[1:0];
        gx1 <= gx_c; gy1 <= gy_c;
        dbg_bg1  <= de0 && dbg_vis && in_dbg;
        st_bg1   <= de0 && st_vis && in_st;
        bar1     <= de0 && st_vis && in_bar;
        bitcell1 <= bitcell_c;
        bitval1  <= bitval_c;
        gap1     <= gap_c;
        dith1    <= x0[0] ^ y0[0];
        word1    <= {lane3[baddr_c[7:2]], lane2[baddr_c[7:2]],
                     lane1[baddr_c[7:2]], lane0[baddr_c[7:2]]};
    end

    // Stage p1 -> p2: character code and font row
    reg [7:0] code1;
    always @* begin
        case (lane1s)
            2'd0: code1 = word1[7:0];
            2'd1: code1 = word1[15:8];
            2'd2: code1 = word1[23:16];
            default: code1 = word1[31:24];
        endcase
        if (src1 == SRC_LIT) code1 = lit1;
    end

    reg [7:0]  r2 = 0, g2 = 0, b2 = 0;
    reg        de2 = 0, hs2 = 0, vs2 = 0;
    reg [1:0]  src2 = 0;
    reg [2:0]  gx2 = 0, gy2 = 0;
    reg        dbg_bg2 = 0, st_bg2 = 0, bar2 = 0, bitcell2 = 0, bitval2 = 0, gap2 = 0, dith2 = 0;
    reg [7:0]  glyph2 = 0;

    always @(posedge pclk) begin
        r2 <= r1; g2 <= g1; b2 <= b1;
        de2 <= de1; hs2 <= hs1; vs2 <= vs1;
        src2 <= src1; gx2 <= gx1; gy2 <= gy1;
        dbg_bg2 <= dbg_bg1; st_bg2 <= st_bg1; bar2 <= bar1;
        bitcell2 <= bitcell1; bitval2 <= bitval1; gap2 <= gap1; dith2 <= dith1;
        glyph2 <= font[{code1[6:0], gy1}];
    end

    // Stage p2 -> out: mix
    wire text_on = (src2 == SRC_BUF || src2 == SRC_LIT) && glyph2[gx2];
    wire dot_on  = (src2 == SRC_DOT) && (gx2 >= 3'd1) && (gx2 <= 3'd6) &&
                   (gy2 >= 3'd1) && (gy2 <= 3'd6);
    reg [23:0] dot_rgb;
    always @* begin
        if (f_err != 0)    dot_rgb = 24'hFF2020;
        else if (f_wrc)    dot_rgb = 24'hFFA000;
        else if (f_act)    dot_rgb = 24'h00E000;
        else if (f_saved)  dot_rgb = 24'h00C0E0;
        else               dot_rgb = 24'h606060;
    end

    always @(posedge pclk) begin
        out_de <= de2; out_hs <= hs2; out_vs <= vs2;
        if (dbg_bg2 || st_bg2) begin
            if (text_on) begin
                {out_r, out_g, out_b} <= 24'hFFFFFF;
            end else if (dot_on) begin
                {out_r, out_g, out_b} <= dot_rgb;
            end else if (gap2) begin
                {out_r, out_g, out_b} <= 24'h101018;
            end else if (bitcell2) begin
                {out_r, out_g, out_b} <= bitval2 ? 24'h008000 : 24'h900000;
            end else if (bar2) begin
                {out_r, out_g, out_b} <= 24'h40A0FF;
            end else if (dith2) begin
                {out_r, out_g, out_b} <= (st_bg2 && f_err != 0) ? 24'h600000 : 24'h101018;
            end else begin
                {out_r, out_g, out_b} <= {r2, g2, b2};
            end
        end else begin
            {out_r, out_g, out_b} <= {r2, g2, b2};
        end
    end

endmodule
