//  Copyright (C) 2026 Rodimus

// Two-screen layout for a dual-monitor game. Eight modes (layout): 0 Vert T/B, 1 Horz T|B, 2 Horz B|T, 3 Vert B/T,
// 4 Top, 5 Bottom, 6 Split Top->HDMI (CRT = bottom), 7 Split Top->CRT (HDMI = bottom).
//
// HDMI: both screens go into a DDR3 framebuffer (32 bpp {0,B,G,R}, 2048-byte rows, 16 MB per buffer from FB_BASE),
// the framework scaler reads it through fb_en / fb_base / fb_w / fb_h / ar_x / ar_y (the core wires FB_STRIDE = 2048).
// DDRAM_* is a write-only port, 64-beat bursts. fb_en is low in modes 4 / 5 and while direct_video is high.
//
// TWO_CLOCKS = 0: both screens share one timing (ce_pix / syncs / blanks, bot_rgb on the same raster). The native
// output is a pass-through of the top or bottom screen (modes 4 / 5 / 6 / 7), a stacked Horz picture (modes 1 / 2,
// 2 x W pixels at 4 clk, one line late) or a stacked Vert picture (modes 0 / 3, 31 kHz, 2 x LINES lines, nat31 = 1).
// The framebuffer is triple buffered, one frame behind. LINE_CLK is the length of one input line in clk, measured
// from the first visible pixel: LC_VIS0 is the free-running line counter value at the falling edge of hblank_in,
// BL_VIS0 the line counter value at the falling edge of vblank_in. HS / VS positions follow the input syncs.
// The Vert picture is built from a pool of NS line slots (H + 8 or more, 255 at most).
//
// TWO_CLOCKS = 1: the bottom screen has its own ce_pix_b / hs_in_b / vs_in_b / hblank_in_b / vblank_in_b (bot_rgb
// belongs to that set). Each screen writes the framebuffer on its own beam timing. The framebuffer has four
// buffers (64 MB from FB_BASE), each half-written by one screen: the scaler shows a buffer only when both halves
// hold a completed frame, so no screen tears. The native stacked modes (0 - 3) do not exist: the native output
// carries the top screen (primary timing) for modes 0 - 4 and 7, the bottom screen (_b timing) for modes 5 and 6;
// nat31 = 0.
//
// RAM borrow (TWO_CLOCKS = 0): while borrow = 1 the 64K x 12 line store belongs to the core - both ports read / write
// through bw_a_* / bw_b_* (q one clk after the address), the layout's own line-store accesses are held off. Raise it
// only while the layout is idle (a one-screen board: modes 4 / 5 pass-through, fb off); the Vert pool is rebuilt on its
// own once borrow drops. Unconnected borrow inputs read 0 (tri0): an instance without them behaves as before.
// TWO_CLOCKS = 1 has no line store: bw_a_q / bw_b_q = 0.

// verilator lint_off DECLFILENAME
module dual_screen_layout #(
    parameter int          W          = 256,      // visible pixels per screen (256 only: two 64-beat bursts per row)
    parameter int          H          = 224,      // visible lines per screen
    parameter int          LINE_CLK   = 2560,     // clk per input line, multiple of 8, <= 4095 (TWO_CLOCKS = 0)
    parameter int          LINES      = 262,      // input lines per frame (TWO_CLOCKS = 0)
    parameter int          LC_VIS0    = 25,       // line counter at the first visible pixel (TWO_CLOCKS = 0)
    parameter int          BL_VIS0    = 16,       // frame line counter at the first visible line (TWO_CLOCKS = 0)
    parameter int          HS_W       = 192,      // native hsync width in clk (TWO_CLOCKS = 0)
    parameter int          VS_OFF     = 1,        // native Horz vsync starts this many lines after the input vsync
    parameter int          VS_H       = 3,        // native vsync height in input lines (TWO_CLOCKS = 0)
    parameter int          HS_LC0     = 2200,     // hsync position until the first input hsync is measured
    parameter int          VS_BL0     = 244,      // vsync line until the first input vsync is measured
    parameter int          NS         = 232,      // Vert line pool slots, 255 at most (TWO_CLOCKS = 0)
    parameter [31:0]       FB_BASE    = 32'h33000000,   // DDR3 byte address, 8-byte aligned
    parameter int          AR_X       = 4,        // aspect of one screen: AR_X : AR_Y
    parameter int          AR_Y       = 3,
    parameter int          TWO_CLOCKS = 0
)
(
    input  logic        clk,
    input  logic  [2:0] layout,
    input  logic        direct_video,
    input  logic        dim,

    input  logic        ce_pix,
    input  logic        hs_in, vs_in, hblank_in, vblank_in,
    input  logic [23:0] top_rgb,            // {R, G, B}
    input  logic [23:0] bot_rgb,

    // verilator lint_off UNUSED
    input  logic        ce_pix_b,           // bottom screen timing (TWO_CLOCKS = 1 only)
    input  logic        hs_in_b, vs_in_b, hblank_in_b, vblank_in_b,
    // verilator lint_on UNUSED

    output logic        ce_out,
    output logic        hs_out, vs_out, hblank_out, vblank_out,
    output logic [23:0] rgb_out,
    output logic        nat31,

    output logic        fb_en,
    output logic [11:0] fb_w,
    output logic [11:0] fb_h,
    output logic [11:0] ar_x,
    output logic [11:0] ar_y,
    output logic [31:0] fb_base,
    input  logic        fb_vbl,

    output logic        DDRAM_CLK,
    input  logic        DDRAM_BUSY,
    output logic  [7:0] DDRAM_BURSTCNT,
    output logic [28:0] DDRAM_ADDR,
    output logic        DDRAM_RD,
    output logic [63:0] DDRAM_DIN,
    output logic  [7:0] DDRAM_BE,
    output logic        DDRAM_WE,

    // line-store borrow (see the header)
    // verilator lint_off UNUSED
    input  tri0         borrow,             // TWO_CLOCKS = 0 only
    input  tri0  [15:0] bw_a_addr,
    input  tri0  [11:0] bw_a_d,
    input  tri0         bw_a_we,
    input  tri0  [15:0] bw_b_addr,
    input  tri0  [11:0] bw_b_d,
    input  tri0         bw_b_we,
    // verilator lint_on UNUSED
    output logic [11:0] bw_a_q,
    output logic [11:0] bw_b_q
);

localparam [28:0] FB0_W    = FB_BASE[31:3];
localparam [11:0] FB_W1    = 12'(W);
localparam [11:0] FB_W2    = 12'(2 * W);
localparam [11:0] FB_H1    = 12'(H);
localparam [11:0] FB_H2    = 12'(2 * H);
localparam [11:0] AR_X1    = 12'(AR_X);
localparam [11:0] AR_X2    = 12'(2 * AR_X);
localparam [11:0] AR_Y1    = 12'(AR_Y);
localparam [11:0] AR_Y2    = 12'(2 * AR_Y);
localparam  [7:0] XOFF_B   = 8'(W / 2);
localparam  [8:0] YOFF_B   = 9'(H);
localparam  [8:0] LAST_Y   = 9'(H - 1);

wire en_top  = layout != 3'd7;
wire en_bot  = layout != 3'd6;
wire fb_on   = (layout != 3'd4 && layout != 3'd5) && !direct_video;
wire horz    = layout == 3'd1 || layout == 3'd2;
wire vert    = layout == 3'd0 || layout == 3'd3;
wire bot_1st = layout == 3'd2 || layout == 3'd3;
assign fb_w  = horz ? FB_W2 : FB_W1;
assign fb_h  = vert ? FB_H2 : FB_H1;
assign ar_x  = horz ? AR_X2 : AR_X1;
assign ar_y  = vert ? AR_Y2 : AR_Y1;
wire  [7:0] xoff_w [2];
wire  [8:0] yoff   [2];
assign xoff_w[0] = (horz &&  bot_1st) ? XOFF_B : 8'd0;   assign yoff[0] = (vert &&  bot_1st) ? YOFF_B : 9'd0;
assign xoff_w[1] = (horz && !bot_1st) ? XOFF_B : 8'd0;   assign yoff[1] = (vert && !bot_1st) ? YOFF_B : 9'd0;

localparam W_IDLE = 3'd0, W_ADDR = 3'd1, W_PRIME = 3'd2, W_DATA = 3'd3, W_NEXT = 3'd4;

generate
if (TWO_CLOCKS == 0) begin : g_one

    localparam [11:0] LC_LAST = 12'(LINE_CLK - 1);
    localparam [11:0] LC_HALF = 12'(LINE_CLK / 2);
    localparam [11:0] LC_V0   = 12'(LC_VIS0);
    localparam  [9:0] NP_LAST = 10'(LINE_CLK / 4 - 1);
    localparam  [9:0] NP_HALF = 10'(LINE_CLK / 8);
    localparam  [8:0] BL_LAST = 9'(LINES - 1);
    localparam  [8:0] BL_V0   = 9'(BL_VIS0);
    localparam  [8:0] BL_V1   = 9'(BL_VIS0 + 1);
    localparam  [8:0] BL_VE   = 9'(BL_VIS0 + H);
    localparam  [8:0] BL_CE   = 9'(BL_VIS0 + H - 1);
    localparam  [9:0] X0H     = 10'(LC_VIS0 / 4);
    localparam  [9:0] X1H     = 10'(LC_VIS0 / 4 + 2 * W - 1);
    localparam  [8:0] X0V     = 9'(LC_VIS0 / 8);
    localparam  [8:0] X1V     = 9'(LC_VIS0 / 8 + W - 1);
    localparam [10:0] FREE_AT = 11'(4 * (LC_VIS0 / 8 + W + 1));
    localparam  [9:0] OUT0    = 10'(2 * BL_VIS0 + 2 + H);
    localparam  [9:0] OUTWRAP = 10'(2 * LINES - (2 * BL_VIS0 + 2 + H));
    localparam  [9:0] VIS_V   = 10'(2 * H);
    localparam  [9:0] VS_V0   = 10'(2 * BL_VIS0);
    localparam  [9:0] VS_VH   = 10'(2 * VS_H);
    localparam  [8:0] VS_O0   = 9'(VS_OFF);
    localparam  [8:0] VS_O1   = 9'(VS_OFF + VS_H);
    localparam [12:0] HS_WID  = 13'(HS_W);
    localparam  [9:0] W_PX    = 10'(W);
    localparam  [9:0] H_PX    = 10'(H);
    localparam  [7:0] NSLOT   = 8'(NS);

    wire nat_top = layout == 3'd4 || layout == 3'd7;
    wire nat_h = horz;
    wire nat_v = vert;
    assign nat31 = nat_v;
    wire scr_1st = bot_1st;

    logic [11:0] lc = 12'd0;
    logic  [8:0] bl = 9'd0;
    logic        hb_d = 1'b1, vb_d = 1'b1, hs_d = 1'b0, vs_d = 1'b0;
    logic [11:0] hs_lc = 12'(HS_LC0);
    logic  [8:0] vs_bl = 9'(VS_BL0);
    always_ff @(posedge clk) begin
        hb_d <= hblank_in; vb_d <= vblank_in; hs_d <= hs_in; vs_d <= vs_in;
        lc <= (lc == LC_LAST) ? 12'd0 : lc + 12'd1;
        if (lc == LC_LAST) bl <= (bl == BL_LAST) ? 9'd0 : bl + 9'd1;
        if (!hblank_in && hb_d) lc <= LC_V0;
        if (!vblank_in && vb_d) bl <= BL_V0;
        if (hs_in && !hs_d) hs_lc <= lc;
        if (vs_in && !vs_d) vs_bl <= bl;
    end

    wire  [9:0] lp  = lc[11:2];
    wire  [9:0] np  = (lp == NP_LAST) ? 10'd0 : lp + 10'd1;
    wire  [8:0] nbl = (lp == NP_LAST) ? ((bl == BL_LAST) ? 9'd0 : bl + 9'd1) : bl;

    wire        h_vis_l = nbl >= BL_V1 && nbl <= BL_VE;
    wire        h_t0    = nbl[0] ^ BL_V1[0];
    wire  [9:0] h_x2    = np - X0H;
    wire        h_vis   = h_vis_l && np >= X0H && np <= X1H;
    wire        h_scr   = (h_x2 >= W_PX) ? ~scr_1st : scr_1st;
    wire        h_hs    = {1'b0, np, 2'b00} >= {1'b0, hs_lc} && {1'b0, np, 2'b00} < {1'b0, hs_lc} + HS_WID;
    wire        h_vs    = nbl >= vs_bl + VS_O0 && nbl < vs_bl + VS_O1;

    wire        v_half  = np >= NP_HALF;
    wire  [8:0] v_opv   = v_half ? 9'(np - NP_HALF) : np[8:0];
    wire  [9:0] v_m     = {nbl, v_half};
    wire  [9:0] v_rr    = (v_m >= OUT0) ? v_m - OUT0 : v_m + OUTWRAP;
    wire        v_vis   = v_rr < VIS_V && v_opv >= X0V && v_opv <= X1V;
    wire        v_hs    = {v_opv, 3'b000} >= hs_lc && {v_opv, 3'b000} < hs_lc + 12'(HS_W);
    wire  [9:0] v_vsm   = {vs_bl, 1'b0} - VS_V0;
    wire        v_vs    = v_rr >= v_vsm && v_rr < v_vsm + VS_VH;

    wire        c_half  = lc >= LC_HALF;
    wire [10:0] c_olc   = c_half ? 11'(lc - LC_HALF) : lc[10:0];
    wire  [9:0] c_m     = {bl, c_half};
    wire  [9:0] c_rr    = (c_m >= OUT0) ? c_m - OUT0 : c_m + OUTWRAP;
    wire        c_sord  = c_rr >= H_PX;
    wire  [7:0] c_t     = 8'(c_sord ? c_rr - H_PX : c_rr);
    wire        c_scr   = c_sord ? ~scr_1st : scr_1st;

    logic [15:0] ls_wa, ls_ra;
    logic [11:0] ls_wd, lsb_d;
    logic        ls_we = 1'b0, lsb_pend = 1'b0;
    logic  [7:0] lsb_slot;
    wire  [11:0] ls_q;
    // verilator lint_off PINMISSING
    // verilator lint_off PINCONNECTEMPTY
    dpram_dc #(.widthad_a(16), .width_a(12)) linestore
    (
        .clock_a(clk), .address_a(borrow ? bw_a_addr : ls_wa), .data_a(borrow ? bw_a_d : ls_wd),
        .wren_a(borrow ? bw_a_we : ls_we), .q_a(bw_a_q),
        .clock_b(clk), .address_b(borrow ? bw_b_addr : ls_ra), .data_b(bw_b_d), .wren_b(borrow & bw_b_we), .q_b(ls_q)
    );
    assign bw_b_q = ls_q;
    // verilator lint_on PINCONNECTEMPTY
    // verilator lint_on PINMISSING

    logic  [7:0] fl_head = 8'd0, fl_tail = 8'd0, fl_wa, fl_wd;
    logic        fl_we;
    wire   [7:0] fl_q;
    // verilator lint_off PINMISSING
    // verilator lint_off PINCONNECTEMPTY
    dpram_dc #(.widthad_a(8), .width_a(8)) freelist
    (
        .clock_a(clk), .address_a(fl_wa), .data_a(fl_wd), .wren_a(fl_we), .q_a(),
        .clock_b(clk), .address_b(fl_head), .data_b(8'd0), .wren_b(1'b0), .q_b(fl_q)
    );
    // verilator lint_on PINCONNECTEMPTY
    // verilator lint_on PINMISSING
    logic  [8:0] mp_wa, mp_wd, mp_ra;
    logic        mp_we;
    wire   [8:0] mp_q;
    // verilator lint_off PINMISSING
    // verilator lint_off PINCONNECTEMPTY
    dpram_dc #(.widthad_a(9), .width_a(9)) linemap
    (
        .clock_a(clk), .address_a(mp_wa), .data_a(mp_wd), .wren_a(mp_we), .q_a(),
        .clock_b(clk), .address_b(mp_ra), .data_b(9'd0), .wren_b(1'b0), .q_b(mp_q)
    );
    // verilator lint_on PINCONNECTEMPTY
    // verilator lint_on PINMISSING

    logic        ini = 1'b1;
    logic  [9:0] ini_c = 10'd0;
    logic  [2:0] lay_q = 3'd0;
    logic        cap_ok_t = 1'b0, cap_ok_b = 1'b0;
    logic  [7:0] v_slot_t, v_slot_b, rd_slot;
    logic        rd_valid = 1'b0;
    wire   [7:0] fl_cnt = fl_tail - fl_head;
    wire   [7:0] cap_t  = 8'(bl - BL_V0);
    wire         cap_line = bl >= BL_V0 && bl <= BL_CE;

    always_ff @(posedge clk) begin
        fl_we <= 1'b0;
        mp_we <= 1'b0;
        lay_q <= layout;
        if (layout != lay_q && (layout == 3'd0 || layout == 3'd3)) begin ini <= 1'b1; ini_c <= 10'd0; end
        if (ini) begin
            ini_c <= ini_c + 10'd1;
            if (ini_c < {2'd0, NSLOT}) begin fl_we <= 1'b1; fl_wa <= ini_c[7:0]; fl_wd <= ini_c[7:0]; end
            mp_we <= 1'b1; mp_wa <= ini_c[8:0]; mp_wd <= 9'd0;
            if (ini_c == 10'd511) begin ini <= 1'b0; fl_head <= 8'd0; fl_tail <= NSLOT; cap_ok_t <= 1'b0; cap_ok_b <= 1'b0; rd_valid <= 1'b0; end
        end else if (nat_v) begin
            if (lc == 12'd8 && cap_line) mp_ra <= {1'b0, cap_t};
            if (lc == 12'd10 && cap_line) begin
                if (mp_q[8])                    begin v_slot_t <= mp_q[7:0]; cap_ok_t <= 1'b1; end
                else if (fl_cnt != 8'd0)        begin v_slot_t <= fl_q; fl_head <= fl_head + 8'd1; cap_ok_t <= 1'b1; end
                else                                  cap_ok_t <= 1'b0;
                mp_ra <= {1'b1, cap_t};
            end
            if (lc == 12'd12 && cap_line) begin
                if (mp_q[8])                    begin v_slot_b <= mp_q[7:0]; cap_ok_b <= 1'b1; end
                else if (fl_cnt != 8'd0)        begin v_slot_b <= fl_q; fl_head <= fl_head + 8'd1; cap_ok_b <= 1'b1; end
                else                                  cap_ok_b <= 1'b0;
            end
            if (lc == 12'd13 && cap_line) begin mp_we <= 1'b1; mp_wa <= {1'b0, cap_t}; mp_wd <= {cap_ok_t, v_slot_t}; end
            if (lc == 12'd14 && cap_line) begin mp_we <= 1'b1; mp_wa <= {1'b1, cap_t}; mp_wd <= {cap_ok_b, v_slot_b}; end
            if (c_olc == 11'd0) mp_ra <= {c_scr, c_t};
            if (c_olc == 11'd2) begin rd_slot <= mp_q[7:0]; rd_valid <= mp_q[8] && c_rr < VIS_V; end
            if (c_olc == FREE_AT && rd_valid) begin
                fl_we <= 1'b1; fl_wa <= fl_tail; fl_wd <= rd_slot; fl_tail <= fl_tail + 8'd1;
                mp_we <= 1'b1; mp_wa <= {c_scr, c_t}; mp_wd <= 9'd0; rd_valid <= 1'b0;
            end
        end
    end

`ifdef VERILATOR
    logic [7:0] fl_min = 8'd255;
    always_ff @(posedge clk) if (nat_v && !ini) begin
        if (fl_cnt < fl_min) fl_min <= fl_cnt;
        if (!vblank_in && vb_d) begin
            if (fl_min < 8'd4) $display("dual_screen_layout: pool low, %0d free slots this frame", fl_min);
            fl_min <= 8'd255;
        end
    end
`endif

    logic        n_vis_a = 1'b0;
    logic        n_hb = 1'b1, n_vb = 1'b1, n_hs = 1'b0, n_vs = 1'b0;
    logic [23:0] n_rgb = 24'd0;
    always_ff @(posedge clk) begin
        if (lc[1:0] == 2'd1) begin
            if (nat_v) begin
                ls_ra <= {rd_slot, 8'(v_opv - X0V)}; n_vis_a <= v_vis && rd_valid;
            end else begin
                ls_ra <= {6'd0, h_t0, h_scr, h_x2[7:0]}; n_vis_a <= h_vis;
            end
        end
        if (lc[1:0] == 2'd3) begin
            n_rgb <= n_vis_a ? {ls_q[11:8], ls_q[11:8], ls_q[7:4], ls_q[7:4], ls_q[3:0], ls_q[3:0]} : 24'd0;
            n_hb  <= nat_v ? !(v_opv >= X0V && v_opv <= X1V) : !(np >= X0H && np <= X1H);
            n_vb  <= nat_v ? !(v_rr < VIS_V) : !h_vis_l;
            n_hs  <= nat_v ? v_hs : h_hs;
            n_vs  <= nat_v ? v_vs : h_vs;
        end
    end

    wire nat_2x = nat_h || nat_v;
    assign ce_out     = nat_2x ? lc[1:0] == 2'd1 : ce_pix;
    assign hs_out     = nat_2x ? n_hs : hs_in;
    assign vs_out     = nat_2x ? n_vs : vs_in;
    assign hblank_out = nat_2x ? n_hb : hblank_in;
    assign vblank_out = nat_2x ? n_vb : vblank_in;
    assign rgb_out    = nat_2x ? n_rgb : nat_top ? top_rgb : bot_rgb;

    logic  [7:0] cx = 8'd0;
    logic  [8:0] cy = 9'd0;
    logic        cpp = 1'b0;
    logic        old_hb = 1'b1, old_vb = 1'b1;
    logic [31:0] ev_top, ev_bot;
    logic        wa_we = 1'b0, wb_pend = 1'b0;
    logic  [8:0] wa_a;
    logic [63:0] wa_d, wb_d;
    logic        line_req = 1'b0;
    logic        req_pp;
    logic  [8:0] req_y;

    wire  [23:0] top_dm = dim ? {1'b0, top_rgb[23:17], 1'b0, top_rgb[15:9], 1'b0, top_rgb[7:1]} : top_rgb;
    wire  [31:0] top_px = {8'd0, top_dm[7:0], top_dm[15:8], top_dm[23:16]};
    wire  [23:0] bot_dm = dim ? {1'b0, bot_rgb[23:17], 1'b0, bot_rgb[15:9], 1'b0, bot_rgb[7:1]} : bot_rgb;
    wire  [31:0] bot_px = {8'd0, bot_dm[7:0], bot_dm[15:8], bot_dm[23:16]};
    wire   [7:0] cap_st = nat_v ? v_slot_t : {6'd0, cy[0], 1'b0};
    wire   [7:0] cap_sb = nat_v ? v_slot_b : {6'd0, cy[0], 1'b1};
    wire         cap_en_t = nat_h || (nat_v && cap_ok_t);
    wire         cap_en_b = nat_h || (nat_v && cap_ok_b);

    logic        w_take;

    always_ff @(posedge clk) begin
        wa_we <= 1'b0;
        ls_we <= 1'b0;
        if (lsb_pend) begin
            lsb_pend <= 1'b0; ls_we <= 1'b1; ls_wa <= {lsb_slot, ls_wa[7:0]}; ls_wd <= lsb_d;
        end
        if (wb_pend) begin
            wb_pend <= 1'b0; wa_we <= 1'b1; wa_a <= {wa_a[8], 1'b1, wa_a[6:0]}; wa_d <= wb_d;
        end
        if (w_take) line_req <= 1'b0;
        if (ce_pix) begin
            old_hb <= hblank_in;
            old_vb <= vblank_in;
            if (!hblank_in && !vblank_in) begin
                cx <= cx + 8'd1;
                if (cap_en_t) begin ls_we <= 1'b1; ls_wa <= {cap_st, cx}; ls_wd <= {top_rgb[23:20], top_rgb[15:12], top_rgb[7:4]}; end
                if (cap_en_b) begin
                    lsb_d <= {bot_rgb[23:20], bot_rgb[15:12], bot_rgb[7:4]}; lsb_slot <= cap_sb; lsb_pend <= 1'b1;
                    if (!cap_en_t) ls_wa <= {cap_st, cx};
                end
                if (!cx[0]) begin ev_top <= top_px; ev_bot <= bot_px; end
                else begin
                    wa_we <= 1'b1; wa_a <= {cpp, 1'b0, cx[7:1]}; wa_d <= {top_px, ev_top};
                    wb_d <= {bot_px, ev_bot}; wb_pend <= 1'b1;
                end
            end
            if (hblank_in && !old_hb && !vblank_in) begin
                line_req <= 1'b1; req_pp <= cpp; req_y <= cy;
                cpp <= ~cpp; cy <= cy + 9'd1; cx <= 8'd0;
            end
            if (!vblank_in && old_vb) begin cy <= 9'd0; cx <= 8'd0; end
        end
    end

    wire [63:0] lb_q;
    logic [8:0] lb_ra;
    // verilator lint_off PINMISSING
    // verilator lint_off PINCONNECTEMPTY
    dpram_dc #(.widthad_a(9), .width_a(64)) linebuf
    (
        .clock_a(clk), .address_a(wa_a), .data_a(wa_d), .wren_a(wa_we), .q_a(),
        .clock_b(clk), .address_b(lb_ra), .data_b(64'd0), .wren_b(1'b0), .q_b(lb_q)
    );
    // verilator lint_on PINCONNECTEMPTY
    // verilator lint_on PINMISSING

    logic  [2:0] wst = W_IDLE;
    logic        wpp, wscr, wchunk;
    logic  [8:0] wy;
    logic  [5:0] ebeat = 6'd0;
    logic [28:0] eaddr;
    logic  [1:0] i_fb = 2'd0, o_fb = 2'd1, l_fb = 2'd2;
    logic        fresh = 1'b0, vbl_pend = 1'b0, old_fbvbl = 1'b0;
    logic  [1:0] fb_ready = 2'd0;
    logic  [2:0] last_layout = 3'd0;
    wire         frame_done = wst == W_NEXT && wchunk && !(!wscr && en_bot) && wy == LAST_Y;

    wire         w_acc  = wst == W_DATA && !DDRAM_BUSY;
    wire  [5:0]  wb_nxt = w_acc ? ebeat + 6'd1 : (wst == W_DATA ? ebeat : 6'd0);
    assign lb_ra  = {wpp, wscr, wchunk, wb_nxt};
    assign w_take = wst == W_IDLE && line_req && fb_on;

    assign DDRAM_CLK      = clk;
    assign DDRAM_BURSTCNT = 8'd64;
    assign DDRAM_ADDR     = eaddr;
    assign DDRAM_RD       = 1'b0;
    assign DDRAM_DIN      = lb_q;
    assign DDRAM_BE       = 8'hFF;
    assign DDRAM_WE       = wst == W_DATA;

    assign fb_base = FB_BASE + {6'd0, o_fb, 24'd0};
    assign fb_en   = fb_on && fb_ready == 2'd3;

    always_ff @(posedge clk) begin
        case (wst)
            W_IDLE:
                if (w_take) begin
                    wpp <= req_pp; wy <= req_y; wchunk <= 1'b0;
                    wscr <= !en_top;
                    wst <= W_ADDR;
                end
            W_ADDR: begin
                eaddr <= FB0_W + {6'd0, i_fb, 21'd0} + {12'd0, 9'(wy + yoff[wscr]), 8'd0} + {21'd0, xoff_w[wscr]}
                       + {22'd0, wchunk, 6'd0};
                ebeat <= 6'd0; wst <= W_PRIME;
            end
            W_PRIME: wst <= W_DATA;
            W_DATA:
                if (!DDRAM_BUSY) begin
                    ebeat <= ebeat + 6'd1;
                    if (ebeat == 6'd63) wst <= W_NEXT;
                end
            W_NEXT:
                if (!wchunk) begin wchunk <= 1'b1; wst <= W_ADDR; end
                else if (!wscr && en_bot) begin wscr <= 1'b1; wchunk <= 1'b0; wst <= W_ADDR; end
                else wst <= W_IDLE;
            default: wst <= W_IDLE;
        endcase

        old_fbvbl <= fb_vbl;
        if (fb_vbl && !old_fbvbl) vbl_pend <= 1'b1;
        if (frame_done) begin
            l_fb <= i_fb; i_fb <= 2'd3 - i_fb - o_fb; fresh <= 1'b1;
            if (fb_ready != 2'd3) fb_ready <= fb_ready + 2'd1;
        end else if (vbl_pend) begin
            vbl_pend <= 1'b0;
            if (fresh) begin o_fb <= l_fb; fresh <= 1'b0; end
        end

        last_layout <= layout;
        if (layout != last_layout || !fb_on) fb_ready <= 2'd0;
    end

end else begin : g_two

    assign bw_a_q = 12'd0;                        // no line store in this mode (see the header)
    assign bw_b_q = 12'd0;

    wire nsel = layout == 3'd5 || layout == 3'd6;
    assign nat31      = 1'b0;
    assign ce_out     = nsel ? ce_pix_b : ce_pix;
    assign hs_out     = nsel ? hs_in_b : hs_in;
    assign vs_out     = nsel ? vs_in_b : vs_in;
    assign hblank_out = nsel ? hblank_in_b : hblank_in;
    assign vblank_out = nsel ? vblank_in_b : vblank_in;
    assign rgb_out    = nsel ? bot_rgb : top_rgb;

    wire        rq_t, rq_b, pp_t, pp_b;
    wire  [8:0] ry_t, ry_b;
    wire [63:0] q_t, q_b;
    logic       tk_t, tk_b;
    logic [7:0] lb_ra;

    dual_screen_layout_cap cap_t
    (
        .clk(clk), .dim(dim), .ce_pix(ce_pix), .hblank(hblank_in), .vblank(vblank_in), .rgb(top_rgb),
        .take(tk_t), .req(rq_t), .req_pp(pp_t), .req_y(ry_t), .ra(lb_ra), .q(q_t)
    );
    dual_screen_layout_cap cap_b
    (
        .clk(clk), .dim(dim), .ce_pix(ce_pix_b), .hblank(hblank_in_b), .vblank(vblank_in_b), .rgb(bot_rgb),
        .take(tk_b), .req(rq_b), .req_pp(pp_b), .req_y(ry_b), .ra(lb_ra), .q(q_b)
    );

    logic  [2:0] wst = W_IDLE;
    logic        wpp, wscr, wchunk, last_sel = 1'b0;
    logic  [8:0] wy;
    logic  [5:0] ebeat = 6'd0;
    logic [28:0] eaddr;

    wire         go_t = rq_t && fb_on && en_top;
    wire         go_b = rq_b && fb_on && en_bot;
    wire         go   = go_t || go_b;
    wire         sel  = (go_t && go_b) ? !last_sel : go_b;
    wire         idle_go = wst == W_IDLE && go;
    assign tk_t = (idle_go && !sel) || (rq_t && !(fb_on && en_top));
    assign tk_b = (idle_go &&  sel) || (rq_b && !(fb_on && en_bot));

    wire         w_acc  = wst == W_DATA && !DDRAM_BUSY;
    wire  [5:0]  wb_nxt = w_acc ? ebeat + 6'd1 : (wst == W_DATA ? ebeat : 6'd0);
    assign lb_ra = {wpp, wchunk, wb_nxt};

    assign DDRAM_CLK      = clk;
    assign DDRAM_BURSTCNT = 8'd64;
    assign DDRAM_ADDR     = eaddr;
    assign DDRAM_RD       = 1'b0;
    assign DDRAM_DIN      = wscr ? q_b : q_t;
    assign DDRAM_BE       = 8'hFF;
    assign DDRAM_WE       = wst == W_DATA;

    logic  [1:0] d_s = 2'd0, best_s = 2'd0, wr0 = 2'd1, wr1 = 2'd1;
    logic        dv = 1'b0, bv = 1'b0, arm_t = 1'b0, arm_b = 1'b0;
    logic  [7:0] cnt0 = 8'd0, cnt1 = 8'd0, sv = 8'd0;
    logic  [7:0] sver [8];
    logic        fbv_d = 1'b0, vbl_pend = 1'b0;
    logic  [2:0] last_layout = 3'd0;

    wire         job_end = wst == W_NEXT && wchunk;
    wire         fin     = job_end && wy == LAST_Y;
    wire         cs      = wscr;
    wire   [1:0] c_sl    = cs ? wr1 : wr0;
    wire   [1:0] o_sl    = cs ? wr0 : wr1;
    wire         en_o    = cs ? en_top : en_bot;
    wire         arm_c   = cs ? arm_b : arm_t;
    wire   [7:0] nv      = (cs ? cnt1 : cnt0) + 8'd1;
    wire   [2:0] ci      = {cs, c_sl};
    wire   [2:0] oi      = {!cs, c_sl};
    wire   [1:0] rf      = bv ? best_s : d_s;
    wire         rf_ok   = bv || dv;
    wire   [2:0] ri_c    = {cs, rf};
    wire   [2:0] ri_o    = {!cs, rf};
    // verilator lint_off UNUSED
    wire   [7:0] df_c    = nv - sver[ri_c];
    wire   [7:0] df_o    = sver[oi] - sver[ri_o];
    // verilator lint_on UNUSED
    wire         o_ok    = !en_o || sv[oi];
    wire         dom     = !rf_ok || (!df_c[7] && (!en_o || !df_o[7]));
    wire         mk_best = arm_c && o_ok && dom;
    wire   [1:0] nb      = mk_best ? c_sl : best_s;
    wire         nbv     = mk_best || bv;
    wire   [3:0] ex      = (4'd1 << d_s) | (nbv ? (4'd1 << nb) : 4'd0) | (4'd1 << c_sl);
    wire         al      = en_o && !ex[o_sl];
    // verilator lint_off UNUSED
    wire   [3:0] ex2     = ex | (en_o ? (4'd1 << o_sl) : 4'd0);
    // verilator lint_on UNUSED
    wire   [1:0] fr      = !ex2[0] ? 2'd0 : !ex2[1] ? 2'd1 : !ex2[2] ? 2'd2 : 2'd3;
    wire   [1:0] nsl     = al ? o_sl : fr;
    wire   [1:0] w_sl    = wscr ? wr1 : wr0;

    assign fb_base = FB_BASE + {6'd0, d_s, 24'd0};
    assign fb_en   = fb_on && dv;

    always_ff @(posedge clk) begin
        case (wst)
            W_IDLE:
                if (idle_go) begin
                    wscr <= sel; last_sel <= sel;
                    wpp <= sel ? pp_b : pp_t;
                    wy  <= sel ? ry_b : ry_t;
                    wchunk <= 1'b0;
                    if ((sel ? ry_b : ry_t) == 9'd0) begin
                        if (sel) arm_b <= 1'b1; else arm_t <= 1'b1;
                    end
                    wst <= W_ADDR;
                end
            W_ADDR: begin
                eaddr <= FB0_W + {6'd0, w_sl, 21'd0} + {12'd0, 9'(wy + yoff[wscr]), 8'd0} + {21'd0, xoff_w[wscr]}
                       + {22'd0, wchunk, 6'd0};
                ebeat <= 6'd0; wst <= W_PRIME;
            end
            W_PRIME: wst <= W_DATA;
            W_DATA:
                if (!DDRAM_BUSY) begin
                    ebeat <= ebeat + 6'd1;
                    if (ebeat == 6'd63) wst <= W_NEXT;
                end
            W_NEXT:
                if (!wchunk) begin wchunk <= 1'b1; wst <= W_ADDR; end
                else wst <= W_IDLE;
            default: wst <= W_IDLE;
        endcase

        fbv_d <= fb_vbl;
        if (fb_vbl && !fbv_d) vbl_pend <= 1'b1;
        if (fin) begin
            if (arm_c) begin
                sv[ci] <= 1'b1; sver[ci] <= nv;
                if (cs) cnt1 <= nv; else cnt0 <= nv;
                if (mk_best) begin best_s <= c_sl; bv <= 1'b1; end
            end
            if (cs) arm_b <= 1'b0; else arm_t <= 1'b0;
            sv[{cs, nsl}] <= 1'b0;
            if (cs) wr1 <= nsl; else wr0 <= nsl;
        end else if (vbl_pend) begin
            vbl_pend <= 1'b0;
            if (bv) begin d_s <= best_s; dv <= 1'b1; bv <= 1'b0; end
        end

        last_layout <= layout;
        if (layout != last_layout || !fb_on) begin sv <= 8'd0; bv <= 1'b0; dv <= 1'b0; arm_t <= 1'b0; arm_b <= 1'b0; end
    end

end
endgenerate

endmodule


// One screen's framebuffer line capture (TWO_CLOCKS = 1): visible pixels at its own ce_pix, paired into 64-bit
// words in a double line buffer (8-bit address {line parity, chunk, beat}); req goes high at the end of a
// visible line with the parity and line number of the finished line and drops on take.
module dual_screen_layout_cap
(
    input  logic        clk,
    input  logic        dim,
    input  logic        ce_pix,
    input  logic        hblank, vblank,
    input  logic [23:0] rgb,
    input  logic        take,
    output logic        req = 1'b0,
    output logic        req_pp = 1'b0,
    output logic  [8:0] req_y = 9'd0,
    input  logic  [7:0] ra,
    output wire  [63:0] q
);

wire  [23:0] dm = dim ? {1'b0, rgb[23:17], 1'b0, rgb[15:9], 1'b0, rgb[7:1]} : rgb;
wire  [31:0] px = {8'd0, dm[7:0], dm[15:8], dm[23:16]};

logic  [7:0] cx = 8'd0;
logic  [8:0] cy = 9'd0;
logic        cpp = 1'b0;
logic        old_hb = 1'b1, old_vb = 1'b1;
logic [31:0] ev;
logic        wa_we = 1'b0;
logic  [7:0] wa_a;
logic [63:0] wa_d;

always_ff @(posedge clk) begin
    wa_we <= 1'b0;
    if (take) req <= 1'b0;
    if (ce_pix) begin
        old_hb <= hblank;
        old_vb <= vblank;
        if (!hblank && !vblank) begin
            cx <= cx + 8'd1;
            if (!cx[0]) ev <= px;
            else begin wa_we <= 1'b1; wa_a <= {cpp, cx[7:1]}; wa_d <= {px, ev}; end
        end
        if (hblank && !old_hb && !vblank) begin
            req <= 1'b1; req_pp <= cpp; req_y <= cy;
            cpp <= ~cpp; cy <= cy + 9'd1; cx <= 8'd0;
        end
        if (!vblank && old_vb) begin cy <= 9'd0; cx <= 8'd0; end
    end
end

// verilator lint_off PINMISSING
// verilator lint_off PINCONNECTEMPTY
dpram_dc #(.widthad_a(8), .width_a(64)) linebuf
(
    .clock_a(clk), .address_a(wa_a), .data_a(wa_d), .wren_a(wa_we), .q_a(),
    .clock_b(clk), .address_b(ra), .data_b(64'd0), .wren_b(1'b0), .q_b(q)
);
// verilator lint_on PINCONNECTEMPTY
// verilator lint_on PINMISSING

endmodule
