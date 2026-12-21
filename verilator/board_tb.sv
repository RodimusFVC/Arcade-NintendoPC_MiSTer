//============================================================================
//  board_tb.sv - the real rtl/nintendopc_dispatcher.sv driven from C++ (common/mister_sim.h).
//============================================================================
`default_nettype none

module board_tb
#(parameter int DDR_LAT = 12, parameter int GUN_X = 128, parameter int GUN_Y = 128,  // -G...: DDR latency, light-gun position
  parameter bit FULL = 1'b0)   // -GFULL=1: the top level's DDR3 path (ddr_rom, ddr_arb, ddr_frame_store) on ddram_sim
(
    input  wire        clk,
    input  wire        reset,
    input  wire  [7:0] in0, in1, in2, in3, in4, in5,
    input  wire        crt_flip,
    input  wire  [7:0] variant,
    input  wire  [7:0] core_byte,
    input  wire  [7:0] flags2,

    input  wire [24:0] ioctl_addr,
    input  wire  [7:0] ioctl_dout,
    input  wire        ioctl_wr0,
    input  wire  [7:0] ioctl_index,

    output wire  [7:0] video_r, video_g, video_b,
    output wire        video_hblank, video_vblank,
    output wire        ce_pix,
    output wire        video_hs, video_vs,
    output wire signed [15:0] audio,
    output wire signed [15:0] audio_r,

    output wire [15:0] cpu_addr,
    output wire        cpu_m1
);

    assign cpu_addr = 16'd0;
    assign cpu_m1   = 1'b0;

    // DDR3 index-0 image (top level ddr_rom, ROM_DDR = 1); harmless when the dispatcher ties its ddr_* ports off
    wire         row_req, row_rdy, byte_rdy;
    wire  [24:0] row_addr, byte_addr;
    wire  [63:0] row_q;
    wire   [7:0] byte_q;
    // +pause_at=F +pause_len=K: the pause button held over display frames F .. F+K-1 (the board stops at its next
    // vblank, the frame store freezes, as in the top level)
    int   pause_at = -1, pause_len = 0, dfr = 0;
    initial begin void'($value$plusargs("pause_at=%d", pause_at)); void'($value$plusargs("pause_len=%d", pause_len)); end
    wire        d_ce, d_hb, d_vb, d_hs, d_vs;
    wire  [7:0] d_r, d_g, d_b;
    // menu screen (PC-10 top monitor): its own dot clock. +screen=2 captures it (timing included) instead of the game
    // screen. +bios=N: Game Options "PC-10 BIOS" (0 Dual, 1 Single, 2 Singleb).
    wire        m_ce, m_hb, m_vb, m_hs, m_vs, single_out, game_mode;
    wire  [7:0] m_r, m_g, m_b;
    bit   scr2;
    int   bios = 0;
    initial begin scr2 = $test$plusargs("screen=2") != 0; void'($value$plusargs("bios=%d", bios)); end
    // BIOS panel keys (in_ports byte 0 bits 0-2, as the top level's pc10_keys: the MRA maps all three to the service
    // id): +chsel_at=F / +chsel2_at=F / +enter_at=F / +reset_at=F press Channel Select / Enter / Reset for 6 game frames
    int   chsel_at = -100, chsel2_at = -100, chsel3_at = -100, enter_at = -100, enter2_at = -100, reset_at = -100;
    initial begin
        void'($value$plusargs("chsel_at=%d", chsel_at)); void'($value$plusargs("chsel2_at=%d", chsel2_at));
        void'($value$plusargs("enter_at=%d", enter_at)); void'($value$plusargs("chsel3_at=%d", chsel3_at));
        void'($value$plusargs("enter2_at=%d", enter2_at));
        void'($value$plusargs("reset_at=%d", reset_at));
    end
    // Players' Choice slot map: the game-ID block's default map (bytes 64 + 26 ..), as the top level loads it
    // +map=a,b,..: the slot map (cart number + 1 per slot, 0 = empty) instead of the default, as a saved one would load
    logic [59:0] slot_map = '0, map_arg = '0;
    bit          map_set = 1'b0;
    initial begin
        string ms; int v [10];
        if ($value$plusargs("map=%s", ms)) begin
            map_set = 1'b1;
            void'($sscanf(ms, "%d,%d,%d,%d,%d,%d,%d,%d,%d,%d", v[0], v[1], v[2], v[3], v[4], v[5], v[6], v[7], v[8], v[9]));
            for (int k = 0; k < 10; k++) map_arg[k * 6 +: 6] = 6'(v[k]);
        end
    end
    always_ff @(posedge clk)
        if (map_set) slot_map <= map_arg;
        else if (ioctl_wr0 && ioctl_index == 8'd1 && ioctl_addr >= 25'd90 && ioctl_addr < 25'd100)
            slot_map[(int'(ioctl_addr) - 90) * 6 +: 6] <= ioctl_dout[5:0];
    wire  [2:0] pc10_keys = {dfr >= reset_at && dfr < reset_at + 6,
                             (dfr >= enter_at && dfr < enter_at + 6) || (dfr >= enter2_at && dfr < enter2_at + 6),
                             (dfr >= chsel_at && dfr < chsel_at + 6) || (dfr >= chsel2_at && dfr < chsel2_at + 6) ||
                             (dfr >= chsel3_at && dfr < chsel3_at + 6)};
    logic       d_vb_q = 1'b1, pause_v = 1'b0;
    wire        pause_cpu = pause_at >= 0 && dfr >= pause_at && dfr < pause_at + pause_len;
    // +rst_at=F: the top level's rebuild reset (65536 clocks) at game frame F, as when the OSD closes after an edit
    int   rst_at = -1;
    logic [16:0] rst_n = 17'd0;
    logic        rst_go = 1'b0;
    initial void'($value$plusargs("rst_at=%d", rst_at));
    always_ff @(posedge clk) begin
        if (rst_at >= 0 && dfr == rst_at && !rst_go) begin rst_go <= 1'b1; rst_n <= 17'h10000; end
        else if (rst_n != 17'd0) rst_n <= rst_n - 17'd1;
    end
    wire        b_reset = reset || rst_n != 17'd0;
    always_ff @(posedge clk) begin
        d_vb_q <= d_vb;
        if (d_vb && !d_vb_q) begin dfr <= dfr + 1; pause_v <= pause_cpu; end
    end

    // rows: dispatcher -> ddr_stall_sim (latency DDR_LAT, or +ddr_lat / +ddr_rnd / +ddr_occ / +ddr_sr at run time)
    // -> ddr_rom_sim (the image, no latency of its own)
    wire         m_row_req, m_row_rdy, s_row_rdy, f_row_rdy;
    wire  [63:0] s_row_q, f_row_q;
    assign row_rdy = FULL ? f_row_rdy : s_row_rdy;
    assign row_q   = FULL ? f_row_q : s_row_q;
    wire  [24:0] m_row_addr;
    wire  [63:0] m_row_q;
    ddr_stall_sim #(.LAT(DDR_LAT)) ddr_stall
    (
        .clk(clk), .active(!d_vb), .row_req(row_req && !FULL), .row_addr(row_addr), .row_q(s_row_q), .row_rdy(s_row_rdy),
        .m_row_req(m_row_req), .m_row_addr(m_row_addr), .m_row_q(m_row_q), .m_row_rdy(m_row_rdy)
    );
    ddr_rom_sim #(.LAT(0), .AW(24)) ddr                 // 16 MB: the Players' Choice image is ~10.6 MB
    (
        .clk(clk), .ioctl_wr0(ioctl_wr0 && ioctl_index == 8'd0), .ioctl_addr(ioctl_addr), .ioctl_dout(ioctl_dout),
        .row_req(m_row_req), .row_addr(m_row_addr), .row_q(m_row_q), .row_rdy(m_row_rdy),
        .byte_addr(byte_addr), .byte_q(byte_q), .byte_rdy(byte_rdy)
    );

    nintendopc_dispatcher dut
    (
        .clk(clk), .reset(b_reset), .pause(pause_v), .variant(variant), .core_byte(core_byte), .game_flags2(flags2),
        .bios_sel(2'(bios)), .slot_map(slot_map), .choice(), .ce_pix(d_ce),
        .in_ports({in5, in4, in3, in2, in1, in0[7:3], pc10_keys}),
        .ioctl_addr(ioctl_addr), .ioctl_dout(ioctl_dout), .ioctl_wr0(ioctl_wr0 && ioctl_index == 8'd0),
        .ioctl_wr1(ioctl_wr0 && ioctl_index == 8'd1),
        .ddr_row_req(row_req), .ddr_row_addr(row_addr), .ddr_row_q(row_q), .ddr_row_rdy(row_rdy),
        .ddr_byte_en(), .ddr_byte_addr(byte_addr), .ddr_byte_q(byte_q), .ddr_byte_rdy(byte_rdy),
        .crt_flip(crt_flip), .h_adj(4'd0), .v_adj(4'd0),
        .gun_x(9'(GUN_X)), .gun_y(9'(GUN_Y)), .xhair_en(1'b0),
        .nv_sel(1'b0), .nv_addr(13'd0), .nv_din(8'd0), .nv_we(1'b0), .nv_q(), .nv_clear(1'b0),
        .video_r(d_r), .video_g(d_g), .video_b(d_b),
        .video_hs(d_hs), .video_vs(d_vs), .video_hblank(d_hb), .video_vblank(d_vb),
        .menu_ce(m_ce), .menu_r(m_r), .menu_g(m_g), .menu_b(m_b), .menu_hs(m_hs), .menu_vs(m_vs),
        .menu_hblank(m_hb), .menu_vblank(m_vb), .single_out(single_out), .game_mode(game_mode), .cart_type(),
        .audio_l(audio), .audio_r(audio_r),
        .hs_address(16'd0), .hs_data_in(8'd0), .hs_data_out(), .hs_write(1'b0)
    );

    // ---- video out: straight from the dispatcher, or (FULL) through the top level's DDR3 path
    generate if (FULL) begin : g_full
        wire        g_rd, g_we, g_busy, g_dout_ready, fs_rd, fs_we, fs_busy, fs_dout_ready;
        wire        D_BUSY, D_RD, D_WE, D_DR;
        wire  [7:0] g_be, fs_burstcnt, fs_be, D_BC, D_BE;
        wire [28:0] g_addr, fs_addr, D_A;
        wire [63:0] g_din, g_dout, fs_din, fs_dout, D_DO, D_DI;
        wire [23:0] fs_rgb;
        wire        fs_hbl, fs_vbl, fs_hs, fs_vs;
        /* verilator lint_off PINCONNECTEMPTY */
        ddr_frame_store #(.W(256), .H(240), .FB_BASE(32'h3A000000), .S(1)) frame_store
        (
            .clk(clk), .reset(reset), .ce_pix(d_ce), .freeze(pause_cpu), .flip(crt_flip),
            .din({d_r, d_g, d_b}), .din2(24'd0), .hbl_in(d_hb), .vbl_in(d_vb), .hs_in(d_hs), .vs_in(d_vs),
            .dout(fs_rgb), .dout2(), .hbl_out(fs_hbl), .vbl_out(fs_vbl), .hs_out(fs_hs), .vs_out(fs_vs),
            .a_rd(fs_rd), .a_we(fs_we), .a_burstcnt(fs_burstcnt), .a_addr(fs_addr), .a_din(fs_din), .a_be(fs_be),
            .a_busy(fs_busy), .a_dout(fs_dout), .a_dout_ready(fs_dout_ready)
        );
        /* verilator lint_on PINCONNECTEMPTY */
        assign ce_pix = scr2 ? m_ce : d_ce;
        assign {video_r, video_g, video_b} = scr2 ? {m_r, m_g, m_b} : fs_rgb;
        assign {video_hblank, video_vblank, video_hs, video_vs} = scr2 ? {m_hb, m_vb, m_hs, m_vs} : {fs_hbl, fs_vbl, fs_hs, fs_vs};
        // the top level's layout (+layout=N, default 0 = Vert Top/Bottom: framebuffer on) writing its framebuffer
        // through the same client A as the frame store (ddr_burst_mux), as on HW
        int lay_mode = 0;
        initial void'($value$plusargs("layout=%d", lay_mode));
        wire  [7:0] lay_burstcnt, lay_be;
        wire [28:0] lay_addr;
        wire [63:0] lay_din;
        wire        lay_we, lay_busy;
        /* verilator lint_off PINCONNECTEMPTY */
        dual_screen_layout #(.W(256), .H(240), .LINE_CLK(2728), .LINES(262), .LC_VIS0(24), .BL_VIS0(8), .HS_W(200),
                             .VS_OFF(1), .VS_H(3), .HS_LC0(2300), .VS_BL0(250), .NS(248), .FB_BASE(32'h33000000),
                             .AR_X(4), .AR_Y(3), .TWO_CLOCKS(1)) layout
        (
            .clk(clk), .layout(3'(lay_mode)), .direct_video(1'b0), .dim(1'b0),
            .ce_pix(m_ce), .hs_in(m_hs), .vs_in(m_vs), .hblank_in(m_hb), .vblank_in(m_vb),
            .top_rgb({m_r, m_g, m_b}), .bot_rgb(fs_rgb),
            .ce_pix_b(d_ce), .hs_in_b(fs_hs), .vs_in_b(fs_vs), .hblank_in_b(fs_hbl), .vblank_in_b(fs_vbl),
            .ce_out(), .hs_out(), .vs_out(), .hblank_out(), .vblank_out(), .rgb_out(), .nat31(),
            .fb_en(), .fb_w(), .fb_h(), .ar_x(), .ar_y(), .fb_base(), .fb_vbl(1'b0),
            .DDRAM_CLK(), .DDRAM_BUSY(lay_busy), .DDRAM_BURSTCNT(lay_burstcnt), .DDRAM_ADDR(lay_addr),
            .DDRAM_RD(), .DDRAM_DIN(lay_din), .DDRAM_BE(lay_be), .DDRAM_WE(lay_we)
        );
        /* verilator lint_on PINCONNECTEMPTY */
        wire        a_rd, a_we, a_busy, a_dout_ready;
        wire  [7:0] a_burstcnt, a_be;
        wire [28:0] a_addr;
        wire [63:0] a_din, a_dout;
        ddr_burst_mux a_mux
        (
            .clk(clk), .reset(reset),
            .c0_rd(fs_rd), .c0_we(fs_we), .c0_burstcnt(fs_burstcnt), .c0_addr(fs_addr), .c0_din(fs_din), .c0_be(fs_be),
            .c0_busy(fs_busy), .c0_dout(fs_dout), .c0_dout_ready(fs_dout_ready),
            .c1_we(lay_we), .c1_burstcnt(lay_burstcnt), .c1_addr(lay_addr), .c1_din(lay_din), .c1_be(lay_be),
            .c1_busy(lay_busy),
            .m_rd(a_rd), .m_we(a_we), .m_burstcnt(a_burstcnt), .m_addr(a_addr), .m_din(a_din), .m_be(a_be),
            .m_busy(a_busy), .m_dout(a_dout), .m_dout_ready(a_dout_ready)
        );
        ddr_rom #(.ROW_INFL(4)) ddr_rom
        (
            .clk(clk), .ioctl_download(1'b0), .ioctl_wr0(1'b0), .ioctl_addr(25'd0), .ioctl_dout(8'd0), .ioctl_wait(),
            .row_req(row_req), .row_addr(row_addr), .row_q(f_row_q), .row_rdy(f_row_rdy),
            .byte_en(1'b0), .byte_addr(25'd0), .byte_q(), .byte_rdy(),
            .ram_we(1'b0), .ram_addr(25'd0), .ram_din(64'd0), .ram_be(8'd0), .ram_wbusy(),
            .sr_we(1'b0), .sr_addr(29'd0), .sr_din(64'd0), .sr_be(8'd0),
            .DDRAM_CLK(), .DDRAM_BUSY(g_busy), .DDRAM_BURSTCNT(), .DDRAM_ADDR(g_addr), .DDRAM_DOUT(g_dout),
            .DDRAM_DOUT_READY(g_dout_ready), .DDRAM_RD(g_rd), .DDRAM_DIN(g_din), .DDRAM_BE(g_be), .DDRAM_WE(g_we)
        );
        ddr_arb #(.SAME_CLK(1'b1), .G_INFL(4), .CHUNK(8), .RWIN_G(8)) ddr_arb
        (
            .clk(clk), .clk_sys(clk),
            .sr_we(1'b0), .sr_addr(29'd0), .sr_din(64'd0), .sr_be(8'd0),
            .g_rd(g_rd), .g_we(g_we), .g_addr(g_addr), .g_din(g_din), .g_be(g_be),
            .g_busy(g_busy), .g_dout(g_dout), .g_dout_ready(g_dout_ready),
            .a_rd(a_rd), .a_we(a_we), .a_burstcnt(a_burstcnt), .a_addr(a_addr), .a_din(a_din), .a_be(a_be),
            .a_busy(a_busy), .a_dout(a_dout), .a_dout_ready(a_dout_ready),
            .DDRAM_CLK(), .DDRAM_BUSY(D_BUSY), .DDRAM_BURSTCNT(D_BC), .DDRAM_ADDR(D_A), .DDRAM_DOUT(D_DO),
            .DDRAM_DOUT_READY(D_DR), .DDRAM_RD(D_RD), .DDRAM_DIN(D_DI), .DDRAM_BE(D_BE), .DDRAM_WE(D_WE)
        );
        ddram_sim ddram
        (
            .clk(clk), .ioctl_wr0(ioctl_wr0 && ioctl_index == 8'd0), .ioctl_addr(ioctl_addr), .ioctl_dout(ioctl_dout),
            .DDRAM_BUSY(D_BUSY), .DDRAM_BURSTCNT(D_BC), .DDRAM_ADDR(D_A), .DDRAM_DOUT(D_DO), .DDRAM_DOUT_READY(D_DR),
            .DDRAM_RD(D_RD), .DDRAM_DIN(D_DI), .DDRAM_BE(D_BE), .DDRAM_WE(D_WE)
        );
    end else begin : g_direct
        assign ce_pix = scr2 ? m_ce : d_ce;
        assign {video_r, video_g, video_b} = scr2 ? {m_r, m_g, m_b} : {d_r, d_g, d_b};
        assign {video_hblank, video_vblank, video_hs, video_vs} = scr2 ? {m_hb, m_vb, m_hs, m_vs} : {d_hb, d_vb, d_hs, d_vs};
    end endgenerate

endmodule
`default_nettype wire
