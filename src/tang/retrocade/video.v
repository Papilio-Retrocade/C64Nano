// video.v - Retrocade variant with the papilio_overlay between the scandoubler and the OSD
//
// Same as misc/video.v plus:
//   * a synthetic data-enable window (the core picture has no DE; the window is centred the
//     same way the OSD centres itself, from the scandoubler hs/vs)
//   * retrocade_overlay between the scandoubler and the OSD, so the OSD menu stays on top
//   * the sync given to the OSD is the overlay's delayed sync, and the analyzer's sync is
//     delayed by the same number of clocks, so the picture and the OSD stay where they were

module video (
          input	   clk,
          input    clk_pixel_x5,
          input    pll_lock,
          input [8:0] audio_div,

          input    ntscmode,
	      input	   vs_in_n,
	      input	   hs_in_n,
          input    de_in,

	      input [3:0]  r_in,
	      input [3:0]  g_in,
	      input [3:0]  b_in,

          input [15:0] audio_l,
          input [15:0] audio_r,

          output osd_status,

          // (spi) interface from MCU
          input	   mcu_start,
          input	   mcu_osd_strobe,
          input [7:0]  mcu_data,

          // values that can be configure by the user via osd          
          input [1:0]  system_scanlines,
          input [1:0]  system_volume,
          input [1:0]  system_screen,

          // papilio_overlay
          input [1:0]  overlay_status,
          input        overlay_debug,
          input        ov_sd_busy,
          input        ov_sd_wr,
          input        ov_loading,
          input [15:0] ov_debug_bits,
          input        ov_rst,
          output       ov_led,

	      // hdmi/tdms
	      output	   tmds_clk_n,
	      output	   tmds_clk_p,
	      output [2:0] tmds_d_n,
	      output [2:0] tmds_d_p  
	      );
   



/* -------------------- HDMI video and audio -------------------- */

// generate 48khz audio clock
reg clk_audio;

reg [8:0] aclk_cnt;
reg vresetD;

always @(posedge clk) begin
    // divisor = pixel clock / 48000 / 2 - 1
    if(aclk_cnt < audio_div)
        aclk_cnt <= aclk_cnt + 9'd1;
    else begin
        aclk_cnt <= 9'd0;
        clk_audio <= ~clk_audio;
    end
end

wire vreset;
wire [1:0] vmode;

// The picture reaches the HDMI encoder OV_DELAY clocks later than before (1 register stage
// + 4 overlay stages). Start the HDMI frame counters the same amount later.
localparam OV_DELAY = 5;
reg [OV_DELAY-1:0] hs_dly, vs_dly;
always @(posedge clk) begin
    hs_dly <= { hs_dly[OV_DELAY-2:0], hs_in_n };
    vs_dly <= { vs_dly[OV_DELAY-2:0], vs_in_n };
end

video_analyzer video_analyzer (
   .clk(clk),
   .vs(vs_dly[OV_DELAY-1]),
   .hs(hs_dly[OV_DELAY-1]),
   .de(de_in),
   .screen(system_screen),
   .ntscmode(ntscmode),
   .mode(vmode),
   .vreset(vreset)
);  

wire sd_hs_n, sd_vs_n; 
wire [5:0] sd_r;
wire [5:0] sd_g;
wire [5:0] sd_b;
  
scandoubler #(11) scandoubler (
        // system interface
        .clk_sys(clk),
        .bypass(1'b0),
        .ce_divider(1'b1),
        .pixel_ena(),

        // scanlines (00-none 01-25% 10-50% 11-75%)
        .scanlines(system_scanlines),

        // shifter video interface
        .hs_in(hs_in_n),
        .vs_in(vs_in_n),
        .r_in( r_in ),
        .g_in( g_in ),
        .b_in( b_in ),

        // output interface
        .hs_out(sd_hs_n),
        .vs_out(sd_vs_n),
        .r_out(sd_r),
        .g_out(sd_g),
        .b_out(sd_b)
);

// ---- synthetic data enable, centred like the OSD ----
reg        shsD, svsD;
reg [11:0] shcnt, shcntL;
reg [9:0]  svcnt, svcntL;
always @(posedge clk) begin
    shsD <= sd_hs_n;
    if(sd_hs_n && !shsD) begin            // end of hsync
        shcntL <= shcnt;
        shcnt  <= 12'd0;
        svsD   <= sd_vs_n;
        if(!sd_vs_n && svsD) begin        // start of vsync
            svcntL <= svcnt;
            svcnt  <= 10'd0;
        end else
            svcnt <= svcnt + 10'd1;
    end else
        shcnt <= shcnt + 12'd1;
end

wire [11:0] ov_w = (system_screen == 2'd0) ? 12'd720 :
                   ((ntscmode ? 12'd848 : 12'd832) + ((system_screen == 2'd2) ? 12'd80 : 12'd0));
wire [9:0]  ov_h = ntscmode ? ((system_screen == 2'd0) ? 10'd480 : 10'd484) : 10'd576;
// The picture is not centred in the line the way the OSD assumes: measured on the HDMI
// capture (PAL, screen = Normal) the top-left of the picture is 96 pixels right and 16
// lines below the window the centre rule gives (the OSD itself sits left of and above the
// middle for the same reason). NTSC and the wide/overscan modes were not measured.
localparam OV_DX = 96;
localparam OV_DY = 16;
wire [11:0] ov_x0 = (shcntL >> 1) - (ov_w >> 1) + OV_DX;
wire [9:0]  ov_y0 = (svcntL >> 1) - (ov_h >> 1) + OV_DY;
wire        ov_de_w = (shcnt >= ov_x0) && (shcnt < ov_x0 + ov_w) &&
                      (svcnt >= ov_y0) && (svcnt < ov_y0 + ov_h);

// one register stage so DE and the pixel leave the same clock edge
reg [5:0] ov_ri, ov_gi, ov_bi;
reg       ov_dei, ov_hsi, ov_vsi;
always @(posedge clk) begin
    ov_ri <= sd_r; ov_gi <= sd_g; ov_bi <= sd_b;
    ov_dei <= ov_de_w;
    ov_hsi <= sd_hs_n;
    ov_vsi <= ~sd_vs_n;                   // active high for the overlay's frame start
end

wire [7:0] ov_ro, ov_go, ov_bo;
wire       ov_deo, ov_hso, ov_vso;

retrocade_overlay #(
    .LED_HOLD_CLKS(1_575_000),            // 50 ms of clk (31.5 MHz)
    .FONT_FILE    ("overlay_font.hex"),
    .TEXT_FILE    ("overlay_text.hex"),
    .FRAME_BITS   (16),                   // the core is nearly full: smaller counters
    .COUNT_BITS   (8)
) overlay (
    .clk(clk), .rst(ov_rst),
    .status_mode(overlay_status), .debug_on(overlay_debug),
    .sd_busy(ov_sd_busy), .sd_wr(ov_sd_wr), .loading(ov_loading), .saved(1'b0),
    .progress(8'd0), .error_code(8'd0),
    .debug_bits(ov_debug_bits),
    .txt_we(4'd0), .txt_waddr(6'd0), .txt_wdata(32'd0),
    .led_activity(ov_led),
    .pclk(clk),
    // scandoubler gives 6 bits per colour: replicate the top bits
    .in_r({ov_ri, ov_ri[5:4]}), .in_g({ov_gi, ov_gi[5:4]}), .in_b({ov_bi, ov_bi[5:4]}),
    .in_de(ov_dei), .in_hs(ov_hsi), .in_vs(ov_vsi),
    .out_r(ov_ro), .out_g(ov_go), .out_b(ov_bo),
    .out_de(ov_deo), .out_hs(ov_hso), .out_vs(ov_vso)
);

wire [5:0] osd_r;
wire [5:0] osd_g;
wire [5:0] osd_b;  

osd_u8g2 osd_u8g2 (
        .clk(clk),
        .reset(!pll_lock),

        .data_in_strobe(mcu_osd_strobe),
        .data_in_start(mcu_start),
        .data_in(mcu_data),

        .hs(ov_hso),
        .vs(~ov_vso),
		     
        .r_in(ov_ro[7:2]),
        .g_in(ov_go[7:2]),
        .b_in(ov_bo[7:2]),
		     
        .r_out(osd_r),
        .g_out(osd_g),
        .b_out(osd_b),
        .osd_status(osd_status)
);   

wire [2:0] tmds;
wire tmds_clock;

// scale audio for valume by signed division
wire [15:0] audio_vol_l = 
    (system_volume == 2'd0)?16'd0:
    (system_volume == 2'd1)?{ {2{audio_l[15]}}, audio_l[15:2] }:
    (system_volume == 2'd2)?{ audio_l[15], audio_l[15:1] }:
    audio_l;

wire [15:0] audio_vol_r = 
    (system_volume == 2'd0)?16'd0:
    (system_volume == 2'd1)?{ {2{audio_r[15]}}, audio_r[15:2] }:
    (system_volume == 2'd2)?{ audio_r[15], audio_r[15:1] }:
    audio_r;

hdmi #(
   .AUDIO_RATE(48000), 
   .AUDIO_BIT_WIDTH(16),
   .VENDOR_NAME( { "MiSTle", 16'd0} ),
   .PRODUCT_DESCRIPTION( {"C64", 64'd0} )
) hdmi(
  .clk_pixel_x5(clk_pixel_x5),
  .clk_pixel(clk),
  .clk_audio(clk_audio),
  .audio_sample_word( { audio_vol_l, audio_vol_r } ),
  .tmds(tmds),
  .tmds_clock(tmds_clock),

  // video input
  .stmode(vmode),    // current video mode PAL/NTSC/MONO
  .screen(system_screen),
  .reset(vreset),    // signal to synchronize HDMI
  // Atari STE outputs 4 bits per color. Scandoubler outputs 6 bits (to be
  // able to implement dark scanlines) and HDMI expects 8 bits per color
  .rgb( { osd_r, 2'b00, osd_g, 2'b00, osd_b, 2'b00 } )
);

// differential output
ELVDS_OBUF tmds_bufds [3:0] (
        .I({tmds_clock, tmds}),
        .O({tmds_clk_p, tmds_d_p}),
        .OB({tmds_clk_n, tmds_d_n})
);

endmodule
