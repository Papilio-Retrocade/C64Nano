// retrocade_overlay.v - Papilio overlay adapter for Retrocade cores
//
// Cores have no Wishbone bus. Their settings come from FPGA Companion
// through the core's sysctrl.v as single-character value ids:
//   "s" status overlay: 0 Off, 1 On activity, 2 Always
//   "d" debug overlay:  0 Off, 1 On
// Add two registers for them to sysctrl.v and pass them in here.
//
// Place this between the core's picture and Companion's OSD mixer, so the
// OSD menu always draws on top. Cores with 15-bit colour expand to 8 bits
// per channel at the wiring, e.g. {c[4:0], c[4:2]}.
//
// TEXT_FILE (optional) is a 40-line $readmemh file of 32-bit words holding
// text bytes 0x00-0x9F (status line, debug lines 0-2, bit labels), made by
// tools/make_text_hex.py. It is copied into the text buffer after reset,
// so the core name, build hash and bit labels cost no logic. The core can
// also write text at run time through the txt_* ports.
//
// SPDX-License-Identifier: MIT

module retrocade_overlay #(
    parameter SCALE_SHIFT   = 1,
    parameter HOLD_FRAMES   = 120,
    parameter LED_HOLD_CLKS = 1350000,   // set to 50 ms of the core clock
    parameter FONT_FILE     = "overlay_font.hex",
    parameter TEXT_FILE     = "",
    parameter FRAME_BITS    = 32,        // see overlay_core: 16 saves about 160 cells
    parameter COUNT_BITS    = 16         // 8 saves about 100 cells
) (
    input  wire        clk,              // core clock (sysctrl / sd_card side)
    input  wire        rst,

    // From sysctrl.v (FPGA Companion ids "s" and "d")
    input  wire [1:0]  status_mode,
    input  wire        debug_on,

    // Activity from the core
    input  wire        sd_busy,          // sd_card.v busy
    input  wire        sd_wr,            // the current SD transfer is a write
    input  wire        loading,          // ROM / image streaming in
    input  wire        saved,            // pulse when a save has been written
    input  wire [7:0]  progress,         // 0 = no bar
    input  wire [7:0]  error_code,       // 0 = no error
    input  wire [15:0] debug_bits,

    // Optional run-time text writes (tie txt_we to 0 if unused)
    input  wire [3:0]  txt_we,
    input  wire [5:0]  txt_waddr,
    input  wire [31:0] txt_wdata,

    output wire        led_activity,

    // Video
    input  wire        pclk,
    input  wire [7:0]  in_r,
    input  wire [7:0]  in_g,
    input  wire [7:0]  in_b,
    input  wire        in_de,
    input  wire        in_hs,
    input  wire        in_vs,
    output wire [7:0]  out_r,
    output wire [7:0]  out_g,
    output wire [7:0]  out_b,
    output wire        out_de,
    output wire        out_hs,
    output wire        out_vs
);

    // ---- copy TEXT_FILE into the text buffer after reset ----
    reg  [31:0] init_rom [0:39];
    integer k;
    initial begin
        for (k = 0; k < 40; k = k + 1) init_rom[k] = 32'h20202020;
        if (TEXT_FILE != "") $readmemh(TEXT_FILE, init_rom);
    end

    reg  [5:0]  init_addr = 6'd0;
    reg         init_busy = 1'b1;
    reg  [31:0] init_word = 32'h20202020;
    reg  [5:0]  init_waddr = 6'd0;
    reg         init_we = 1'b0;

    always @(posedge clk) begin
        if (rst) begin
            init_addr <= 6'd0;
            init_busy <= 1'b1;
            init_we   <= 1'b0;
        end else begin
            init_we <= 1'b0;
            if (init_busy) begin
                init_word  <= init_rom[init_addr];
                init_waddr <= init_addr;
                init_we    <= 1'b1;
                if (init_addr == 6'd39) init_busy <= 1'b0;
                init_addr  <= init_addr + 1'b1;
            end
        end
    end

    wire [3:0]  c_we    = init_we ? 4'hF       : (init_busy ? 4'h0 : txt_we);
    wire [5:0]  c_waddr = init_we ? init_waddr : txt_waddr;
    wire [31:0] c_wdata = init_we ? init_word  : txt_wdata;

    overlay_core #(
        .SCALE_SHIFT  (SCALE_SHIFT),
        .HOLD_FRAMES  (HOLD_FRAMES),
        .LED_HOLD_CLKS(LED_HOLD_CLKS),
        .FONT_FILE    (FONT_FILE),
        .FRAME_BITS   (FRAME_BITS),
        .COUNT_BITS   (COUNT_BITS)
    ) u_core (
        .hclk        (clk),
        .hrst        (rst),
        .status_mode (status_mode),
        .debug_on    (debug_on),
        .act         (sd_busy | loading),
        .act_wr      (sd_busy & sd_wr),
        .saved       (saved),
        .progress    (progress),
        .error_code  (error_code),
        .debug_bits  (debug_bits),
        .txt_we      (c_we),
        .txt_waddr   (c_waddr),
        .txt_wdata   (c_wdata),
        .led_activity(led_activity),
        .frame_count (),
        .pclk        (pclk),
        .in_r(in_r), .in_g(in_g), .in_b(in_b),
        .in_de(in_de), .in_hs(in_hs), .in_vs(in_vs),
        .out_r(out_r), .out_g(out_g), .out_b(out_b),
        .out_de(out_de), .out_hs(out_hs), .out_vs(out_vs)
    );

endmodule
