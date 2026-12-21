// rp2c0xsv - Ricoh RGB PPU (RP2C03B / RP2C04-000x / RC2C05-0x) + RP2C02 test mode, cycle accurate.
// Own design 2026-12-18, clean room: written from the NESdev documentation only (see ../README.md). No
// implementation (netlist, emulator, HDL) was consulted. Copyright (C) 2026 Rodimus, MIT licence (../LICENSE).
//
// MODEL: 0 RP2C02 (NTSC, test mode)  1 RP2C03B  2 RP2C04-000x  3..6 RC2C05-01..04
//
// CLOCKING   ce_m = one pulse per master tick (21.477 MHz).  PPU dot = 4 master ticks; PHASE picks the divider
//            value at reset (the four CPU/PPU alignments).  Two instances with the same reset and PHASE stay
//            identical (Vs. DualSystem).
// CPU BUS    The board decodes $2000-$3FFF into `cs`, gives a[2:0], rw, din and the 2A03's m2.  An access is
//            "executed" on the ce_m tick on which (cs & m2) falls (end of phi2): that tick samples the latched
//            a / rw / din and all write / read side effects take effect on it.  dout is combinational from the
//            live state and shows what a read executed on the next falling tick would return.
// POSITION   dot / line are the position of the window that is currently active.  Every "action of dot D" happens
//            on the dot tick that moves the position INTO D (documented in verify/timing_table.py); bus outputs
//            (ale / rd_n / vaddr) are registered on that same tick, so they are valid for the whole dot window.
// VIDEO      col appears 4 dots after the dot on which the pixel is decided (x = dot - 4); the sprite-0 hit is
//            visible 2 dots after (x = dot - 2).  hsync / vsync / csync are ACTIVE HIGH (1 = in sync).
// Quartus 17: no genvar-in-for loops, no increment operator, 1-D arrays only, sim-only code under `ifdef VERILATOR.
`default_nettype none

module rp2c0xsv #(
    parameter integer MODEL          = 1,
    parameter integer MODEL_RT       = 0,        // 1: the model comes from the model_rt port (latched while por / !rst_n): one rbf, many PPU types
    parameter integer PHASE          = 0,        // master-divider value at reset (0..3)
    parameter integer EXEC_HIGH      = 1,        // a CPU access executes on the cs&m2 tick whose preceding run of high ticks is this long (1 = 2nd tick of phi2); 0 = on the tick after m2 falls (phase-1 timing).  CALIBRATED with ppu_vbl_nmi 05/07/10 (test ROM wins over the docs)
    parameter integer WARMUP         = 1,        // 1: writes to $2000/$2001/$2005/$2006 ignored until (261,1) after reset  #unverified for RGB parts
    parameter integer MASK_DELAY     = 1,        // dots from a $2001 write to the rendering enable  (PPU_registers 'Toggling rendering takes effect approximately 3-4 dots'; PPU_sprite_evaluation says 'immediately': conflict, see REPORT)
    parameter integer NMI_DELAY      = 0,        // dots the vblank flag must have been set before /NMI is driven low (read race window, PPU_frame_timing)  #unverified
    parameter integer DECAY_TICKS    = 12900000, // I/O open-bus decay in master ticks (~600 ms)  #unverified
    parameter integer LINES          = 262,
    parameter integer VBL_LINE       = 241,
    // video timeline (NTSC_video.wiki, reused for CSYNC of the RGB parts: #unverified)
    parameter integer HS_START       = 277,
    parameter integer HS_LEN         = 25,
    parameter integer HB_START       = 268,
    parameter integer HB_END         = 325,
    parameter integer VBLANK_ROW     = 242,
    parameter integer VS_FIRST       = 245,
    parameter integer VS_LAST        = 247,
    parameter integer VP_START       = 277,
    parameter integer SERR_START     = 254
) (
    input  wire        clk,
    input  wire        ce_m,
    input  wire        rst_n,       // /RST pin (warm reset)
    input  wire        por,         // power-on reset
    input  wire [2:0]  model_rt,    // run-time MODEL (0..6) when MODEL_RT = 1; ignored otherwise
    // CPU bus
    input  wire        cs,
    input  wire [2:0]  a,
    input  wire        rw,          // 1 = read
    input  wire        m2,
    input  wire [7:0]  din,
    output wire [7:0]  dout,
    output wire        int_n,
    // PPU bus
    output wire [13:0] va,
    output wire        ale,
    output wire        rd_n,
    output wire        wr_n,
    output wire [7:0]  vd_o,
    input  wire [7:0]  vd_i,
    output wire        vd_oe,
    output wire [13:0] vaddr,
    // video
    output wire [5:0]  col,
    output wire [2:0]  emph,
    output wire [8:0]  dot,
    output wire [8:0]  line,
    output wire        hblank,
    output wire        vblank,
    output wire        hsync,
    output wire        vsync,
    output wire        csync,
    output wire        pix_ce,
    output wire        in_picture,
    // CHR look-ahead (for boards that read pattern data from slow memory): every pattern fetch's address is announced
    // (one-clock la_valid pulse on a dot tick) 3-5 dots before its read: BG low plane when the NT byte is captured,
    // high plane one dot later; sprite low / high at the first two dots of the sprite's 8-dot slot. la_cpu = 1: the
    // announced address is v after a $2006 load / $2007 access (the next $2007 read refills its buffer from there).
    // cpu_rd = the PPU-bus read in progress is the $2007 buffer refill.
    output wire [13:0] la_addr,
    output wire        la_valid,
    output wire        la_cpu,
    output wire        cpu_rd
`ifdef VERILATOR
    ,
    output wire [14:0] dbg_v,
    output wire [14:0] dbg_t,
    output wire [2:0]  dbg_x,
    output wire        dbg_w,
    output wire [3:0]  dbg_vevt,     // {vert, hori, incY, incX} applied on this dot
    output wire        dbg_reload,
    output wire        dbg_shift,
    output wire [7:0]  dbg_oam_addr,
    output wire        dbg_oam_rd,   // primary OAM read this dot (eval odd dots)
    output wire [7:0]  dbg_oam_bus,
    output wire        dbg_soam_we,
    output wire [4:0]  dbg_soam_wa,
    output wire [7:0]  dbg_soam_wd,
    output wire        dbg_vbl,
    output wire        dbg_hit,
    output wire        dbg_ovf,
    output wire [3:0]  dbg_found,
    output wire        dbg_spr0_cur,
    output wire        dbg_odd,
    output wire [7:0]  dbg_ctrl,
    output wire [7:0]  dbg_mask,
    output wire [7:0]  dbg_rdbuf,
    output wire [7:0]  dbg_cap,      // data byte captured at the start of this dot (previous RD dot)
    output wire [3:0]  dbg_cap_kind,
    output wire [4:0]  dbg_idx1,
    output wire        dbg_skip
`endif
);

    // ------------------------------------------------------------------ model constants
    localparam integer PRE    = LINES - 1;
    localparam [8:0] VBL9 = VBL_LINE[8:0];
    localparam [23:0] DECAY24 = DECAY_TICKS[23:0];
    localparam [8:0] HS_START9 = HS_START[8:0];
    localparam [8:0] HS_END9 = HS_START[8:0] + HS_LEN[8:0];
    localparam [8:0] HB_START9 = HB_START[8:0];
    localparam [8:0] HB_END9 = HB_END[8:0];
    localparam [8:0] VBLANK9 = VBLANK_ROW[8:0];
    localparam [8:0] VSF9 = VS_FIRST[8:0];
    localparam [8:0] VSL9 = VS_LAST[8:0];
    localparam [8:0] VSL9P1 = VS_LAST[8:0] + 9'd1;
    localparam [8:0] VP9 = VP_START[8:0];
    localparam [8:0] SERR9 = SERR_START[8:0];
    localparam [2:0] MODEL3 = MODEL[2:0];
    reg  [2:0] model_l = MODEL3;
    always @(posedge clk) if (por || !rst_n) model_l <= model_rt;
    wire [2:0] model_e = (MODEL_RT != 0) ? model_l : MODEL3;   // effective model (constant when MODEL_RT = 0)
    wire IS_05 = (model_e >= 3'd3);
    wire [8:0] pre9 = PRE[8:0];
    wire [8:0] vbl9 = VBL9;
    wire [7:0] ID_MASK = (model_e == 3'd4) ? 8'h3F : 8'h1F;
    wire [7:0] ID_VAL  = (model_e == 3'd3) ? 8'h1B :   // -01: MAME value #unverified (NESdev has no data)
                         (model_e == 3'd4) ? 8'h3D :   // -02
                         (model_e == 3'd5) ? 8'h1C :   // -03
                                             8'h1B;    // -04
    localparam [1:0] M_COPY = 2'd0, M_OVF = 2'd1, M_DONE = 2'd2;

    // ------------------------------------------------------------------ state
    reg [1:0]  ph;
    reg [8:0]  dot_r, line_r;
    reg        odd_r, skip_r;
    reg [14:0] v, t;
    reg [2:0]  fx;
    reg        w;
    reg [7:0]  ctrl, mask;
    reg [2:0]  sh_bg, sh_spr;
    reg [7:0]  oam_addr;
    reg [7:0]  io_latch;
    reg [23:0] age_a, age_b, age_c;        // open-bus decay groups {7:6} {5} {4:0} (every refresh set is a union of them)
    reg        vbl, hit, ovf, ireset, supp;
    reg [1:0]  vbl_age;
    reg [7:0]  rdbuf;
    reg        v_p1, v_p2;
    // CPU access latch
    reg        acc_prev;
    reg [2:0]  acc_cnt;
    reg [7:0]  rd_hold;
    reg [2:0]  a_l;
    reg        rw_l;
    reg [7:0]  din_l;
    // $2007 bus transaction
    reg        tx_req, tx_rw;
    reg [13:0] tx_addr;
    reg [7:0]  tx_data;
    reg [1:0]  tx_state;
    // PPU bus outputs
    reg        ale_r, rd_r, wr_r, vdoe_r;
    reg [13:0] vaddr_r;
    reg [7:0]  vdo_r;
    reg [13:0] la_addr_r;
    reg        la_valid_r, la_cpu_r, cpu_rd_r;
    reg [13:0] ann_lo, ann_hi, la_vlast;   // what was announced for the coming low / high fetch; last v announced
    reg [3:0]  cap_kind;
    // BG
    reg [7:0]  nt_byte, pt_lo_l, pt_hi_l;
    reg [1:0]  at_bits;
    reg [15:0] bg_lo, bg_hi;
    reg [15:0] at_lo, at_hi;            // attribute windows, same alignment as bg_lo/bg_hi (low byte = replicated palette bit)
    // sprites (packed 8 x field)
    reg [63:0] spr_x, spr_lo, spr_hi;
    reg [23:0] spr_at;               // {prio, pal[1:0]} per unit
    reg [7:0]  spt_lo;
    reg        spr0_cur, spr0_next;
    // evaluation
    reg [1:0]  ev_mode;
    reg [1:0]  ev_cpy;
    reg        ev_first;
    reg [7:0]  ev_b;
    reg [3:0]  found;
    reg [4:0]  sptr;
    reg [7:0]  oam_bus;
    // pixel pipeline
    reg [4:0]  idx1, idx2;
    reg [5:0]  col_r;
    reg        pixce_r;
    // video timeline outputs
    reg        hblank_r, vblank_r, hsync_r, vsync_r, csync_r;
    // debug event regs
    reg [3:0]  vevt_r;
    reg        reload_r, shift_r;
    reg        oamrd_r;
    reg [7:0]  cap_data_r;
    reg        soam_we_d;
    reg [4:0]  soam_wa_d;
    reg [7:0]  soam_wd_d;

    // ------------------------------------------------------------------ memories
    reg [7:0]  oam_mem [0:255];
    reg [7:0]  oam_rdata;
    reg        oam_we;
    reg [7:0]  oam_wd;
    reg [7:0]  oam_wa;                 // write address (default oam_addr)
    wire [13:0] va2007 = v[13:0];   // the address $2007 accesses
    reg [7:0]  soam [0:31];
    reg        soam_we;
    reg [4:0]  soam_wa;
    reg [7:0]  soam_wd;
    reg [5:0]  pal [0:31];
    reg        pal_we;
    reg [4:0]  pal_wa;
    reg [5:0]  pal_wd;

    always @(posedge clk) begin
        oam_rdata   <= oam_mem[oam_addr];
        if (oam_we) oam_mem[oam_wa] <= oam_wd;
    end
    always @(posedge clk) if (soam_we) soam[soam_wa] <= soam_wd;
    always @(posedge clk) if (pal_we)  pal[pal_wa]   <= pal_wd;

    // ------------------------------------------------------------------ helpers
    function [4:0] pal_mirror;
        input [4:0] pidx;
        begin
            pal_mirror = (pidx[1:0] == 2'b00) ? {1'b0, pidx[3:0]} : pidx;
        end
    endfunction

    function [7:0] rev8;
        input [7:0] d;
        begin
            rev8 = {d[0], d[1], d[2], d[3], d[4], d[5], d[6], d[7]};
        end
    endfunction

    // ------------------------------------------------------------------ combinational next-state
    reg [1:0]  ph_n;
    reg [8:0]  dot_n, line_n;
    reg        odd_n, skip_n;
    reg [14:0] v_n, t_n;
    reg [2:0]  fx_n;
    reg        w_n;
    reg [7:0]  ctrl_n, mask_n;
    reg [2:0]  sh_bg_n, sh_spr_n;
    reg [7:0]  oam_addr_n;
    reg [7:0]  io_latch_n;
    reg [23:0] age_a_n, age_b_n, age_c_n;
    reg        vbl_n, hit_n, ovf_n, ireset_n, supp_n;
    reg [1:0]  vbl_age_n;
    reg [7:0]  rdbuf_n;
    reg        v_p1_n, v_p2_n;
    reg        acc_prev_n;
    reg [2:0]  acc_cnt_n;
    reg [7:0]  rd_hold_n;
    reg [2:0]  a_l_n;
    reg        rw_l_n;
    reg [7:0]  din_l_n;
    reg        tx_req_n, tx_rw_n;
    reg [13:0] tx_addr_n;
    reg [7:0]  tx_data_n;
    reg [1:0]  tx_state_n;
    reg        ale_n, rd_nn, wr_nn, vdoe_n;
    reg [13:0] vaddr_n;
    reg [7:0]  vdo_n;
    reg [13:0] la_addr_n;
    reg        la_valid_n, la_cpu_n, cpu_rd_n;
    reg [13:0] ann_lo_n, ann_hi_n, la_vlast_n;
    reg [3:0]  cap_kind_n;
    reg [7:0]  nt_byte_n, pt_lo_n, pt_hi_n;
    reg [1:0]  at_bits_n;
    reg [15:0] bg_lo_n, bg_hi_n;
    reg [15:0] at_lo_n, at_hi_n;
    reg [63:0] spr_x_n, spr_lo_n, spr_hi_n;
    reg [23:0] spr_at_n;
    reg [7:0]  spt_lo_n;
    reg        spr0_cur_n, spr0_next_n;
    reg [1:0]  ev_mode_n, ev_cpy_n;
    reg        ev_first_n;
    reg [7:0]  ev_b_n;
    reg [3:0]  found_n;
    reg [4:0]  sptr_n;
    reg [7:0]  oam_bus_n;
    reg [4:0]  idx1_n, idx2_n;
    reg [5:0]  col_n;
    reg [3:0]  vevt_n;
    reg        reload_n, shift_n;
    reg        oamrd_n;
    reg [7:0]  cap_data_n;
    reg        hblank_n, vblank_n, hsync_n, vsync_n, csync_n;
    reg        pixce_n;

    // working variables
    reg        dot_tick, cpu_exec, rst_all;
    reg        en_bg, en_spr, rend, vis_cur, vis_n;
    reg        nfetch, eval_line;
    reg [2:0]  slot, k8;
    reg [2:0]  grp;
    /* verilator lint_off UNUSED */
    reg [8:0]  diff9;   // [2:0] unused (range test uses the upper bits)
    /* verilator lint_on UNUSED */
    reg [7:0]  cap_val, hi_now;
    reg [7:0]  sy, stile;
    /* verilator lint_off UNUSED */
    reg [7:0]  diff;    // [7:4] unused (row is diff[3:0])
    /* verilator lint_on UNUSED */
    /* verilator lint_off UNUSED */
    reg [7:0]  sattr;   // bits 4:2 are the unimplemented attribute bits
    /* verilator lint_on UNUSED */
    reg [3:0]  dff4;
    reg [2:0]  rowb;
    reg        half, valid_slot, did_incx, did_incy;
    reg [7:0]  x_pix;
    reg [1:0]  bgpix, sprpix, u0pix;
    reg [1:0]  bgpal, sel_pal;
    reg        sel_prio, got;
    reg [4:0]  idx_new;
    reg [7:0]  status_v, rd_v, oamrd_v;
    reg [2:0]  a_eff, a_eff_l;
    reg        in_rng, wrap_f;
    reg [7:0]  ux, ulo, uhi;
    reg [2:0]  uat;
    reg [8:0]  vx, vy;
    reg        rend_vis_now;
    reg [4:0]  pidx;
    reg [14:0] vtmp;
    reg [4:0]  cy;
    /* verilator lint_off UNUSED */
    reg [8:0]  dsp;     // dot offset; [8:6] unused
    /* verilator lint_on UNUSED */
    reg [3:0]  bsel;
    integer    i;

    // ---- decode helpers evaluated from live registers
    always @* begin
        en_bg  = (MASK_DELAY == 0) ? mask[3] : ((MASK_DELAY == 1) ? sh_bg[0]  : ((MASK_DELAY == 2) ? sh_bg[1]  : sh_bg[2]));
        en_spr = (MASK_DELAY == 0) ? mask[4] : ((MASK_DELAY == 1) ? sh_spr[0] : ((MASK_DELAY == 2) ? sh_spr[1] : sh_spr[2]));
        rend   = en_bg | en_spr;
        vis_cur = (line_r < 9'd240) || (line_r == pre9);
        rend_vis_now = rend & vis_cur;
        rst_all = (~rst_n) | por;
        dot_tick = ce_m & (ph == 2'd3);
        cpu_exec = (EXEC_HIGH == 0) ? (ce_m & acc_prev & ~(cs & m2)) : (ce_m & cs & m2 & (acc_cnt == EXEC_HIGH[2:0]));
        // register decode (live, for dout)
        a_eff = a;
        if (IS_05) a_eff[0] = a[0] ^ ~(a[1] | a[2]);
        a_eff_l = a_l;
        if (IS_05) a_eff_l[0] = a_l[0] ^ ~(a_l[1] | a_l[2]);
    end

    // ---- read data (live)
    always @* begin
        status_v = {vbl, hit, ovf, io_latch[4:0]};
        if (IS_05) status_v = (status_v & ~ID_MASK) | (ID_VAL & ID_MASK);
        oamrd_v = rend_vis_now ? oam_bus : ((oam_addr[1:0] == 2'd2) ? (oam_rdata & 8'hE3) : oam_rdata);
        pidx = pal_mirror(va2007[4:0]);
        rd_v = io_latch;
        case (a_eff)
            3'd2: rd_v = status_v;
            3'd4: rd_v = oamrd_v;
            3'd7: rd_v = (va2007[13:8] == 6'h3F) ? {io_latch[7:6], pal[pidx] & (mask[0] ? 6'h30 : 6'h3F)} : rdbuf;
            default: rd_v = io_latch;
        endcase
    end
    assign dout = (cs & rw) ? ((EXEC_HIGH != 0 && acc_cnt > EXEC_HIGH[2:0]) ? rd_hold : rd_v) : 8'h00;

    // ---- main next-state
    always @* begin
        // defaults
        ph_n = ph; dot_n = dot_r; line_n = line_r; odd_n = odd_r; skip_n = skip_r;
        v_n = v; t_n = t; fx_n = fx; w_n = w; ctrl_n = ctrl; mask_n = mask;
        sh_bg_n = sh_bg; sh_spr_n = sh_spr; oam_addr_n = oam_addr; io_latch_n = io_latch;
        age_a_n = age_a; age_b_n = age_b; age_c_n = age_c;
        vbl_n = vbl; hit_n = hit; ovf_n = ovf; ireset_n = ireset; supp_n = supp; vbl_age_n = vbl_age;
        rdbuf_n = rdbuf; v_p1_n = v_p1; v_p2_n = v_p2;
        acc_cnt_n = acc_cnt; rd_hold_n = rd_hold; acc_prev_n = acc_prev; a_l_n = a_l; rw_l_n = rw_l; din_l_n = din_l;
        tx_req_n = tx_req; tx_rw_n = tx_rw; tx_addr_n = tx_addr; tx_data_n = tx_data; tx_state_n = tx_state;
        ale_n = ale_r; rd_nn = rd_r; wr_nn = wr_r; vdoe_n = vdoe_r; vaddr_n = vaddr_r; vdo_n = vdo_r;
        la_addr_n = la_addr_r; la_valid_n = 1'b0; la_cpu_n = la_cpu_r; cpu_rd_n = cpu_rd_r;
        ann_lo_n = ann_lo; ann_hi_n = ann_hi; la_vlast_n = la_vlast;
        cap_kind_n = cap_kind;
        nt_byte_n = nt_byte; pt_lo_n = pt_lo_l; pt_hi_n = pt_hi_l; at_bits_n = at_bits;
        bg_lo_n = bg_lo; bg_hi_n = bg_hi; at_lo_n = at_lo; at_hi_n = at_hi;
        spr_x_n = spr_x; spr_lo_n = spr_lo; spr_hi_n = spr_hi; spr_at_n = spr_at; spt_lo_n = spt_lo;
        spr0_cur_n = spr0_cur; spr0_next_n = spr0_next;
        ev_mode_n = ev_mode; ev_cpy_n = ev_cpy; ev_first_n = ev_first; ev_b_n = ev_b;
        found_n = found; sptr_n = sptr; oam_bus_n = oam_bus;
        idx1_n = idx1; idx2_n = idx2; col_n = col_r;
        vevt_n = vevt_r; reload_n = reload_r; shift_n = shift_r; oamrd_n = oamrd_r; cap_data_n = cap_data_r;
        hblank_n = hblank_r; vblank_n = vblank_r; hsync_n = hsync_r; vsync_n = vsync_r; csync_n = csync_r;
        pixce_n = 1'b0;
        oam_we = 1'b0; oam_wd = 8'h00; oam_wa = oam_addr;
        soam_we = 1'b0; soam_wa = 5'd0; soam_wd = 8'h00;
        pal_we = 1'b0; pal_wa = 5'd0; pal_wd = 6'd0;
        did_incx = 1'b0; did_incy = 1'b0;
        cap_val = 8'h00; hi_now = pt_hi_l;
        sy = 8'h00; stile = 8'h00; sattr = 8'h00; diff = 8'h00; dff4 = 4'd0; rowb = 3'd0; half = 1'b0;
        valid_slot = 1'b0; x_pix = 8'd0; bgpix = 2'd0; sprpix = 2'd0; u0pix = 2'd0;
        bgpal = 2'd0; sel_pal = 2'd0; sel_prio = 1'b0; got = 1'b0; idx_new = 5'd0;
        in_rng = 1'b0; diff9 = 9'd0; wrap_f = 1'b0; ux = 8'd0; ulo = 8'd0; uhi = 8'd0; uat = 3'd0;
        vx = 9'd0; vy = 9'd0; vtmp = 15'd0; cy = 5'd0; slot = 3'd0; k8 = 3'd0; grp = 3'd0;
        nfetch = 1'b0; vis_n = 1'b0; eval_line = 1'b0;

        // ------------------------------------------------------------ CPU access latch (every ce_m)
        if (ce_m) begin
            acc_prev_n = cs & m2;
            acc_cnt_n = (cs & m2) ? ((acc_cnt == 3'd7) ? 3'd7 : acc_cnt + 3'd1) : 3'd0;
            if (cpu_exec) rd_hold_n = rd_v;
            if (cs & m2) begin
                a_l_n = a; rw_l_n = rw; din_l_n = din;
            end
        end

        // ------------------------------------------------------------ master divider
        if (ce_m) ph_n = ph + 2'd1;

        // ------------------------------------------------------------ open-bus decay (master ticks)
        if (ce_m) begin
            if (age_a < DECAY24) age_a_n = age_a + 24'd1; else io_latch_n[7:6] = 2'b00;
            if (age_b < DECAY24) age_b_n = age_b + 24'd1; else io_latch_n[5]   = 1'b0;
            if (age_c < DECAY24) age_c_n = age_c + 24'd1; else io_latch_n[4:0] = 5'b00000;
        end

        // ============================================================ DOT TICK
        if (dot_tick) begin
            // ---- next position
            dot_n = dot_r + 9'd1; line_n = line_r; odd_n = odd_r; skip_n = 1'b0;
            if (model_e == 3'd0 && odd_r && rend && line_r == pre9 && dot_r == 9'd339) begin
                dot_n = 9'd0; line_n = 9'd0; odd_n = ~odd_r; skip_n = 1'b1;
            end else if (dot_r == 9'd340) begin
                dot_n = 9'd0;
                if (line_r == pre9) begin line_n = 9'd0; odd_n = ~odd_r; end
                else line_n = line_r + 9'd1;
            end
            vis_n  = (line_n < 9'd240) || (line_n == pre9);
            nfetch = vis_n & rend;
            eval_line = (line_n < 9'd240) & rend;

            pixce_n = 1'b1;
            supp_n = 1'b0;
            vevt_n = 4'd0; reload_n = 1'b0; shift_n = 1'b0; oamrd_n = 1'b0;

            // ---- mask delay chain
            sh_bg_n  = {sh_bg[1:0],  mask[3]};
            sh_spr_n = {sh_spr[1:0], mask[4]};

            // ---- previous dot's RD completion: capture
            cap_val = vd_i;
            cap_data_n = vd_i;
            case (cap_kind)
                4'd1: nt_byte_n = cap_val;                         // BG NT / unused NT
                4'd2: case ({v[6], v[1]})
                    2'd0: at_bits_n = cap_val[1:0];
                    2'd1: at_bits_n = cap_val[3:2];
                    2'd2: at_bits_n = cap_val[5:4];
                    default: at_bits_n = cap_val[7:6];
                endcase
                4'd3: pt_lo_n = cap_val;
                4'd4: begin pt_hi_n = cap_val; hi_now = cap_val; end
                4'd5: spt_lo_n = cap_val;
                4'd6: begin
                    // sprite hi byte: load unit (group = (dot_r - 257) >> 3 at the time of the RD dot: dot_r is the RD dot)
                    dsp = dot_r - 9'd257; grp = dsp[5:3];
                    sattr = soam[{grp, 2'b10}];
                    valid_slot = ({1'b0, grp} < found) && (line_r != pre9);
                    ulo = valid_slot ? (sattr[6] ? rev8(spt_lo) : spt_lo) : 8'h00;
                    uhi = valid_slot ? (sattr[6] ? rev8(cap_val) : cap_val) : 8'h00;
                    spr_lo_n[grp*8 +: 8] = ulo;
                    spr_hi_n[grp*8 +: 8] = uhi;
                end
                default: ;
            endcase
            cap_kind_n = 4'd0;

            // ---- $2006 delayed v load
            if (v_p2) begin v_n = t; v_p2_n = 1'b0; la_valid_n = 1'b1; la_cpu_n = 1'b1; la_addr_n = t[13:0]; la_vlast_n = t[13:0]; end
            if (v_p1) begin v_p2_n = 1'b1; v_p1_n = 1'b0; end


            // ---- vblank / flags
            if (line_n == vbl9 && dot_n == 9'd1) begin
                if (!supp) begin vbl_n = 1'b1; vbl_age_n = 2'd0; end
            end
            if (line_n == pre9 && dot_n == 9'd1) begin
                vbl_n = 1'b0; hit_n = 1'b0; ovf_n = 1'b0;
                if (rst_n) ireset_n = 1'b0;
            end
            if (vbl_n) begin
                if (vbl && vbl_age < 2'd3) vbl_age_n = vbl_age + 2'd1;
            end else vbl_age_n = 2'd0;

            // ---- BG pixel pipeline (evaluate on dot D = x + 2)
            if (line_n < 9'd240 && dot_n >= 9'd2 && dot_n <= 9'd257 && rend) begin
                x_pix = dot_n[7:0] - 8'd2;
                if (en_bg && (x_pix >= 8'd8 || mask[1])) begin
                    bsel = 4'd15 - {1'b0, fx};
                    bgpix = {bg_hi[bsel], bg_lo[bsel]};
                    bgpal = {at_hi[bsel], at_lo[bsel]};
                end
                got = 1'b0;
                for (i = 0; i < 8; i = i + 1) begin
                    ux  = spr_x[i*8 +: 8];
                    ulo = spr_lo[i*8 +: 8];
                    uhi = spr_hi[i*8 +: 8];
                    uat = spr_at[i*3 +: 3];
                    if (ux == 8'd0) begin
                        if (i == 0) u0pix = {uhi[7], ulo[7]};
                        if (!got && en_spr && (x_pix >= 8'd8 || mask[2]) && ({uhi[7], ulo[7]} != 2'd0)) begin
                            got = 1'b1; sprpix = {uhi[7], ulo[7]}; sel_pal = uat[1:0]; sel_prio = uat[2];
                        end
                        spr_lo_n[i*8 +: 8] = {ulo[6:0], 1'b0};
                        spr_hi_n[i*8 +: 8] = {uhi[6:0], 1'b0};
                    end else begin
                        spr_x_n[i*8 +: 8] = ux - 8'd1;
                    end
                end
                // sprite-0 hit
                if (spr0_cur && (u0pix != 2'd0) && (bgpix != 2'd0) && en_spr && en_bg && x_pix != 8'd255 &&
                    (x_pix >= 8'd8 || (mask[1] && mask[2])))
                    hit_n = 1'b1;
                // priority mux
                if (bgpix == 2'd0 && sprpix == 2'd0)      idx_new = 5'd0;
                else if (bgpix == 2'd0)                   idx_new = {1'b1, sel_pal, sprpix};
                else if (sprpix == 2'd0)                  idx_new = {1'b0, bgpal, bgpix};
                else if (!sel_prio)                       idx_new = {1'b1, sel_pal, sprpix};
                else                                      idx_new = {1'b0, bgpal, bgpix};
            end else begin
                idx_new = (!rend && v_n[13:8] == 6'h3F) ? v_n[4:0] : 5'd0;
            end
            idx1_n = idx_new;
            idx2_n = idx1;
            col_n  = pal[pal_mirror(idx2)] & (mask[0] ? 6'h30 : 6'h3F);

            // ---- BG shifters
            if (rend && vis_n) begin
                if ((dot_n >= 9'd2 && dot_n <= 9'd257) || (dot_n >= 9'd322 && dot_n <= 9'd337)) begin
                    bg_lo_n = {bg_lo[14:0], 1'b0};
                    bg_hi_n = {bg_hi[14:0], 1'b1};
                    at_lo_n = {at_lo[14:0], 1'b0};
                    at_hi_n = {at_hi[14:0], 1'b0};
                    shift_n = 1'b1;
                end
                if (((dot_n - 9'd1) & 9'd7) == 9'd0 && ((dot_n >= 9'd9 && dot_n <= 9'd257) || dot_n == 9'd329 || dot_n == 9'd337)) begin
                    bg_lo_n[7:0] = pt_lo_n;              // left-shifting window: MSB (left pixel) leaves first
                    bg_hi_n[7:0] = hi_now;
                    at_lo_n[7:0] = {8{at_bits_n[0]}};
                    at_hi_n[7:0] = {8{at_bits_n[1]}};
                    reload_n = 1'b1;
                end
            end

            // ---- v updates (decision dot == charted dot; PPU_scrolling)
            if (nfetch) begin
                if ((dot_n[2:0] == 3'd0 && dot_n >= 9'd8 && dot_n <= 9'd256) || dot_n == 9'd328 || dot_n == 9'd336) begin
                    if (v_n[4:0] == 5'd31) begin v_n[4:0] = 5'd0; v_n[10] = ~v_n[10]; end
                    else v_n[4:0] = v_n[4:0] + 5'd1;
                    vevt_n[0] = 1'b1; did_incx = 1'b1;
                end
                if (dot_n == 9'd256) begin
                    if (v_n[14:12] != 3'd7) v_n[14:12] = v_n[14:12] + 3'd1;
                    else begin
                        v_n[14:12] = 3'd0;
                        cy = v_n[9:5];
                        if (cy == 5'd29) begin cy = 5'd0; v_n[11] = ~v_n[11]; end
                        else if (cy == 5'd31) cy = 5'd0;
                        else cy = cy + 5'd1;
                        v_n[9:5] = cy;
                    end
                    vevt_n[1] = 1'b1; did_incy = 1'b1;
                end
                if (dot_n == 9'd257) begin
                    v_n[10] = t[10]; v_n[4:0] = t[4:0];
                    vevt_n[2] = 1'b1;
                end
                if (line_n == pre9 && dot_n >= 9'd280 && dot_n <= 9'd304) begin
                    v_n[14:11] = t[14:11]; v_n[9:5] = t[9:5];
                    vevt_n[3] = 1'b1;
                end
            end

            // ---- sprite output units: loads (attr at k=2, X at k=3)
            if (nfetch && dot_n >= 9'd257 && dot_n <= 9'd320) begin
                dsp = dot_n - 9'd257; k8 = dsp[2:0]; grp = dsp[5:3];
                if (k8 == 3'd2) begin
                    sattr = soam[{grp, 2'b10}];
                    spr_at_n[grp*3 +: 3] = {sattr[5], sattr[1:0]};
                end
                if (k8 == 3'd3) spr_x_n[grp*8 +: 8] = soam[{grp, 2'b11}];
            end
            if (nfetch && dot_n == 9'd257) begin
                spr0_cur_n = spr0_next;
            end

            // ---- secondary OAM clear / evaluation (lines 0-239)
            if (eval_line) begin
                if (dot_n == 9'd1) begin
                    found_n = 4'd0; sptr_n = 5'd0; spr0_next_n = 1'b0; ev_mode_n = M_COPY; ev_cpy_n = 2'd0;
                end
                if (dot_n >= 9'd1 && dot_n <= 9'd64) begin
                    oam_bus_n = 8'hFF;
                    if (dot_n[0] == 1'b0) begin
                        soam_we = 1'b1; soam_wa = dot_n[5:1] - 5'd1; soam_wd = 8'hFF;
                    end
                end
                if (dot_n == 9'd65) ev_first_n = 1'b1;
                if (dot_n >= 9'd65 && dot_n <= 9'd256) begin
                    if (dot_n[0] == 1'b1) begin
                        // odd: primary OAM read at oam_addr
                        ev_b_n = oam_rdata; oam_bus_n = oam_rdata; oamrd_n = 1'b1;
                    end else begin
                        // even: write / decide
                        diff9 = {1'b0, line_r[7:0]} - {1'b0, ev_b};   // sprite Y compare against the line being evaluated, no wrap-around ($EF-$FF hide a sprite)
                        in_rng = !diff9[8] && (ctrl[5] ? (diff9[7:4] == 4'd0) : (diff9[7:3] == 5'd0));
                        oam_bus_n = ev_b;
                        case (ev_mode)
                            M_COPY: begin
                                if (ev_cpy != 2'd0) begin
                                    soam_we = 1'b1; soam_wa = sptr; soam_wd = ev_b;
                                    sptr_n = sptr + 5'd1;
                                    wrap_f = (oam_addr == 8'hFF);
                                    oam_addr_n = oam_addr + 8'd1;
                                    ev_cpy_n = ev_cpy - 2'd1;
                                    if (ev_cpy == 2'd1) begin
                                        found_n = found + 4'd1;
                                        if (wrap_f) begin ev_mode_n = M_DONE; oam_addr_n[1:0] = 2'd0; end
                                        else if (found == 4'd7) begin ev_mode_n = M_OVF; oam_addr_n[1:0] = 2'd0; end
                                    end
                                end else begin
                                    soam_we = 1'b1; soam_wa = sptr; soam_wd = ev_b;      // Y written to the next free slot
                                    ev_first_n = 1'b0;
                                    if (in_rng) begin
                                        sptr_n = sptr + 5'd1;
                                        ev_cpy_n = 2'd3;
                                        if (ev_first) spr0_next_n = 1'b1;
                                        oam_addr_n = oam_addr + 8'd1;
                                    end else begin
                                        wrap_f = (oam_addr >= 8'hFC);
                                        oam_addr_n = oam_addr + 8'd4;
                                        if (wrap_f) begin ev_mode_n = M_DONE; oam_addr_n[1:0] = 2'd0; end
                                    end
                                end
                            end
                            M_OVF: begin
                                oam_bus_n = soam[0];
                                if (ev_cpy != 2'd0) begin
                                    wrap_f = (oam_addr == 8'hFF);
                                    oam_addr_n = oam_addr + 8'd1;
                                    ev_cpy_n = ev_cpy - 2'd1;
                                    if (wrap_f) begin ev_mode_n = M_DONE; oam_addr_n[1:0] = 2'd0; end
                                end else if (in_rng) begin
                                    ovf_n = 1'b1;
                                    ev_cpy_n = 2'd3;
                                    wrap_f = (oam_addr == 8'hFF);
                                    oam_addr_n = oam_addr + 8'd1;
                                    if (wrap_f) begin ev_mode_n = M_DONE; oam_addr_n[1:0] = 2'd0; end
                                end else begin
                                    // hardware bug: n and m both increment (m without carry)
                                    wrap_f = (oam_addr[7:2] == 6'd63);
                                    oam_addr_n = {oam_addr[7:2] + 6'd1, oam_addr[1:0] + 2'd1};
                                    if (wrap_f) begin ev_mode_n = M_DONE; oam_addr_n[1:0] = 2'd0; end
                                end
                            end
                            default: begin   // M_DONE: failed copies, n++ each pair
                                oam_bus_n = soam[0];
                                oam_addr_n = {oam_addr[7:2] + 6'd1, 2'b00};
                            end
                        endcase
                    end
                end
            end
            // OAM bus / address while the sprite fetches run (lines 0-239 and pre-render)
            if (nfetch) begin
                if (dot_n >= 9'd257 && dot_n <= 9'd320) begin
                    oam_addr_n = 8'd0;
                    dsp = dot_n - 9'd257; grp = dsp[5:3]; k8 = dsp[2:0];
                    oam_bus_n = soam[{grp, (k8[2] ? 2'b11 : k8[1:0])}];
                    oamrd_n = 1'b0;
                end else if (dot_n >= 9'd321 && dot_n <= 9'd340) begin
                    oam_bus_n = soam[0];
                end
            end
            if (nfetch == 1'b0 && vis_n && dot_n == 9'd0) oam_bus_n = oam_bus;

            // ---- PPU bus: outputs for the new position
            ale_n = 1'b0; rd_nn = 1'b1; wr_nn = 1'b1; vdoe_n = 1'b0; cpu_rd_n = 1'b0;
            vaddr_n = v_n[13:0];
            if (nfetch && ((dot_n >= 9'd1 && dot_n <= 9'd256) || (dot_n >= 9'd321 && dot_n <= 9'd340))) begin
                dsp = dot_n - 9'd1; slot = dsp[2:0];
                case (slot)
                    3'd0: begin ale_n = 1'b1; vaddr_n = {2'b10, v[11:0]}; end
                    3'd1: begin rd_nn = 1'b0; vaddr_n = vaddr_r; cap_kind_n = 4'd1; end
                    3'd2: begin
                        ale_n = 1'b1; vaddr_n = (dot_n >= 9'd337) ? {2'b10, v[11:0]} : {2'b10, v[11:10], 4'b1111, v[9:7], v[4:2]};
                        if (dot_n < 9'd337) begin
                            la_valid_n = 1'b1; la_cpu_n = 1'b0; la_addr_n = {1'b0, ctrl[4], nt_byte_n, 1'b0, v[14:12]}; ann_lo_n = la_addr_n;
                        end
                    end
                    3'd3: begin
                        rd_nn = 1'b0; vaddr_n = vaddr_r; cap_kind_n = (dot_n >= 9'd337) ? 4'd0 : 4'd2;
                        if (dot_n < 9'd337) begin
                            la_valid_n = 1'b1; la_cpu_n = 1'b0; la_addr_n = {1'b0, ctrl[4], nt_byte_n, 1'b1, v[14:12]}; ann_hi_n = la_addr_n;
                        end
                    end
                    3'd4: begin
                        ale_n = 1'b1; vaddr_n = {1'b0, ctrl[4], nt_byte_n, 1'b0, v[14:12]};
                        if (vaddr_n != ann_lo) begin la_valid_n = 1'b1; la_cpu_n = 1'b0; la_addr_n = vaddr_n; end   // late: changed by a CPU write
                    end
                    3'd5: begin rd_nn = 1'b0; vaddr_n = vaddr_r; cap_kind_n = 4'd3; end
                    3'd6: begin
                        ale_n = 1'b1; vaddr_n = {1'b0, ctrl[4], nt_byte_n, 1'b1, v[14:12]};
                        if (vaddr_n != ann_hi) begin la_valid_n = 1'b1; la_cpu_n = 1'b0; la_addr_n = vaddr_n; end
                    end
                    default: begin rd_nn = 1'b0; vaddr_n = vaddr_r; cap_kind_n = 4'd4; end
                endcase
            end else if (nfetch && dot_n >= 9'd257 && dot_n <= 9'd320) begin
                dsp = dot_n - 9'd257; k8 = dsp[2:0]; grp = dsp[5:3];
                sy    = soam[{grp, 2'b00}];
                stile = soam[{grp, 2'b01}];
                sattr = soam[{grp, 2'b10}];
                // row within the sprite for the line being fetched for (pre-render: line number -1 #unverified)
                diff = ((line_n == pre9) ? 8'hFF : line_n[7:0]) - sy;
                dff4 = sattr[7] ? ~diff[3:0] : diff[3:0];
                rowb = dff4[2:0];
                half = dff4[3];
                case (k8)
                    3'd0: begin
                        ale_n = 1'b1;
                        if (dot_n == 9'd257) vaddr_n = {2'b10, v_n[11:8], v[7:0]};   // mix: upper bits after the hori(v) copy, low byte before it
                        else                 vaddr_n = {2'b10, v[11:0]};
                        la_valid_n = 1'b1; la_cpu_n = 1'b0;
                        la_addr_n = ctrl[5] ? {1'b0, stile[0], stile[7:1], half, 1'b0, rowb} : {1'b0, ctrl[3], stile, 1'b0, rowb};
                        ann_lo_n = la_addr_n;
                    end
                    3'd1: begin
                        rd_nn = 1'b0; vaddr_n = vaddr_r; cap_kind_n = 4'd1;
                        la_valid_n = 1'b1; la_cpu_n = 1'b0;
                        la_addr_n = ctrl[5] ? {1'b0, stile[0], stile[7:1], half, 1'b1, rowb} : {1'b0, ctrl[3], stile, 1'b1, rowb};
                        ann_hi_n = la_addr_n;
                    end
                    3'd2: begin ale_n = 1'b1; vaddr_n = {2'b10, v[11:0]}; end
                    3'd3: begin rd_nn = 1'b0; vaddr_n = vaddr_r; end
                    3'd4, 3'd6: begin
                        ale_n = 1'b1;
                        if (ctrl[5]) vaddr_n = {1'b0, stile[0], stile[7:1], half, k8[1], rowb};
                        else         vaddr_n = {1'b0, ctrl[3], stile, k8[1], rowb};
                        if (vaddr_n != (k8[1] ? ann_hi : ann_lo)) begin la_valid_n = 1'b1; la_cpu_n = 1'b0; la_addr_n = vaddr_n; end
                    end
                    3'd5: begin rd_nn = 1'b0; vaddr_n = vaddr_r; cap_kind_n = 4'd5; end
                    default: begin rd_nn = 1'b0; vaddr_n = vaddr_r; cap_kind_n = 4'd6; end
                endcase
            end else if (nfetch == 1'b0 && skip_n == 1'b0 && vis_n == 1'b0) begin
                // vblank / post-render: idle, v on the bus (or a pending $2007 transaction below)
                vaddr_n = v_n[13:0];
            end
            if (rend && line_n < 9'd241 && dot_n == 9'd0 && !skip_n) begin
                vaddr_n = {1'b0, ctrl[4], nt_byte_n, 1'b0, v[14:12]};     // 'BG lsbit address only' #unverified derivation
            end
            if (skip_n) begin
                rd_nn = 1'b0; vaddr_n = vaddr_r; cap_kind_n = 4'd0;       // last tick of the dummy NT fetch happens here
            end

            // ---- $2007 transaction on the free bus
            if (!nfetch && !skip_n) begin
                if (tx_state == 2'd2) begin
                    if (tx_rw) rdbuf_n = vd_i;
                    tx_state_n = 2'd0;
                    vaddr_n = v_n[13:0];
                end else if (tx_state == 2'd1) begin
                    vaddr_n = tx_addr;
                    if (tx_rw) begin rd_nn = 1'b0; cpu_rd_n = 1'b1; end else begin wr_nn = 1'b0; vdoe_n = 1'b1; vdo_n = tx_data; end
                    tx_state_n = 2'd2;
                end else if (tx_req) begin
                    ale_n = 1'b1; vaddr_n = tx_addr; tx_state_n = 2'd1; tx_req_n = 1'b0;
                end
            end else begin
                if (tx_state != 2'd0) begin
                    if (tx_state == 2'd2 && tx_rw) rdbuf_n = vd_i;
                    tx_state_n = 2'd0;
                end
                tx_req_n = 1'b0;
            end

            // ---- look-ahead of v for the next $2007 refill: any change of v outside the rendering fetches
            if (!nfetch && !la_valid_n && v_n[13:0] != la_vlast) begin
                la_valid_n = 1'b1; la_cpu_n = 1'b1; la_addr_n = v_n[13:0]; la_vlast_n = v_n[13:0];
            end

            // ---- video timeline
            if (dot_n >= 9'd3) begin vx = dot_n - 9'd3; vy = line_n; end
            else begin vx = dot_n + 9'd338; vy = (line_n == 9'd0) ? pre9 : line_n - 9'd1; end
            hsync_n  = (vx >= HS_START9) && (vx < HS_END9);
            hblank_n = (vx >= HB_START9) && (vx <= HB_END9);
            vblank_n = (vy >= VBLANK9);
            vsync_n  = (vy >= VSF9) && (vy <= VSL9);
            csync_n  = hsync_n;
            if (vy == VSF9)                                  csync_n = hsync_n | (vx >= VP9);
            else if (vy > VSF9 && vy <= VSL9)                csync_n = hsync_n | (vx >= VP9) | (vx < SERR9);
            else if (vy == VSL9P1)                           csync_n = hsync_n | (vx < SERR9);

        end // dot_tick


        // ============================================================ CPU ACCESS EXECUTION
        if (cpu_exec) begin
            // any access refreshes the I/O latch (reads of write-only / status handled below)
            if (!rw_l) begin
                io_latch_n = din_l; age_a_n = 24'd0; age_b_n = 24'd0; age_c_n = 24'd0;
            end
            case (a_eff_l)
                3'd0: if (!rw_l && !ireset) begin
                    ctrl_n = din_l; t_n[11:10] = ctrl_n[1:0];
                end
                3'd1: if (!rw_l && !ireset) mask_n = din_l;
                3'd2: if (rw_l) begin
                    vbl_n = 1'b0; w_n = 1'b0;
                    io_latch_n[7:5] = status_v[7:5]; age_a_n = 24'd0; age_b_n = 24'd0;
                    if (line_r == vbl9 && dot_r == 9'd0) supp_n = 1'b1;
                    if (!vbl_n) vbl_age_n = 2'd0;
                end
                3'd3: if (!rw_l) oam_addr_n = din_l;
                3'd4: begin
                    if (rw_l) begin
                        io_latch_n = oamrd_v; age_a_n = 24'd0; age_b_n = 24'd0; age_c_n = 24'd0;
                    end else if (rend_vis_now) begin
                        oam_addr_n = {oam_addr[7:2] + 6'd1, oam_addr[1:0]};     // glitchy increment, no write
                    end else begin
                        oam_we = 1'b1; oam_wd = din_l; oam_addr_n = oam_addr + 8'd1;
                    end
                end
                3'd5: if (!rw_l && !ireset) begin
                    if (!w) begin t_n[4:0] = din_l[7:3]; fx_n = din_l[2:0]; w_n = 1'b1; end
                    else begin t_n[9:5] = din_l[7:3]; t_n[14:12] = din_l[2:0]; w_n = 1'b0; end
                end
                3'd6: if (!rw_l && !ireset) begin
                    if (!w) begin t_n[13:8] = din_l[5:0]; t_n[14] = 1'b0; w_n = 1'b1; end
                    else begin t_n[7:0] = din_l; w_n = 1'b0; v_p1_n = 1'b1; end
                end
                default: begin   // 7
                    tx_req_n = 1'b1; tx_rw_n = rw_l; tx_addr_n = va2007; tx_data_n = din_l;
                    if (rw_l) begin
                        // read: palette bypass returns palette data, buffer reload follows on the bus
                        if (va2007[13:8] == 6'h3F) begin
                            io_latch_n[5:0] = rd_v[5:0]; age_b_n = 24'd0; age_c_n = 24'd0;
                        end else begin
                            io_latch_n = rdbuf; age_a_n = 24'd0; age_b_n = 24'd0; age_c_n = 24'd0;
                        end
                    end else if (va2007[13:8] == 6'h3F) begin
                        pal_we = 1'b1; pal_wa = pal_mirror(va2007[4:0]); pal_wd = din_l[5:0];
                    end
                    // v increment
                    if (rend_vis_now) begin
                        if (!did_incx) begin
                            if (v_n[4:0] == 5'd31) begin v_n[4:0] = 5'd0; v_n[10] = ~v_n[10]; end
                            else v_n[4:0] = v_n[4:0] + 5'd1;
                        end
                        if (!did_incy) begin
                            if (v_n[14:12] != 3'd7) v_n[14:12] = v_n[14:12] + 3'd1;
                            else begin
                                v_n[14:12] = 3'd0;
                                cy = v_n[9:5];
                                if (cy == 5'd29) begin cy = 5'd0; v_n[11] = ~v_n[11]; end
                                else if (cy == 5'd31) cy = 5'd0;
                                else cy = cy + 5'd1;
                                v_n[9:5] = cy;
                            end
                        end
                    end else begin
                        vtmp = v_n + (ctrl[2] ? 15'd32 : 15'd1);
                        v_n = vtmp;
                        if (!la_valid_n) begin la_valid_n = 1'b1; la_cpu_n = 1'b1; la_addr_n = vtmp[13:0]; la_vlast_n = vtmp[13:0]; end
                    end
                end
            endcase
        end

        // ============================================================ RESET
        if (rst_all) begin
            ph_n = PHASE[1:0]; dot_n = 9'd0; line_n = 9'd0; odd_n = 1'b0; skip_n = 1'b0;
            ctrl_n = 8'h00; mask_n = 8'h00; sh_bg_n = 3'd0; sh_spr_n = 3'd0;
            t_n = 15'd0; fx_n = 3'd0; w_n = 1'b0; rdbuf_n = 8'h00;
            ireset_n = (WARMUP != 0); supp_n = 1'b0; vbl_age_n = 2'd0;
            v_p1_n = 1'b0; v_p2_n = 1'b0;
            tx_req_n = 1'b0; tx_state_n = 2'd0;
            ale_n = 1'b0; rd_nn = 1'b1; wr_nn = 1'b1; vdoe_n = 1'b0; cap_kind_n = 4'd0;
            la_valid_n = 1'b0; la_cpu_n = 1'b0; cpu_rd_n = 1'b0; ann_lo_n = 14'h3FFF; ann_hi_n = 14'h3FFF; la_vlast_n = 14'h3FFF;
            acc_prev_n = 1'b0; acc_cnt_n = 3'd0;
            idx1_n = 5'd0; idx2_n = 5'd0;
            ev_mode_n = M_COPY; ev_cpy_n = 2'd0; found_n = 4'd0; sptr_n = 5'd0;
            spr0_cur_n = 1'b0; spr0_next_n = 1'b0;
            spr_x_n = 64'd0; spr_lo_n = 64'd0; spr_hi_n = 64'd0; spr_at_n = 24'd0;
            vevt_n = 4'd0; reload_n = 1'b0; shift_n = 1'b0; oamrd_n = 1'b0;
            if (por) begin
                v_n = 15'd0; oam_addr_n = 8'd0; vbl_n = 1'b0; hit_n = 1'b0; ovf_n = 1'b0;
                io_latch_n = 8'h00; age_a_n = 24'd0; age_b_n = 24'd0; age_c_n = 24'd0;
                bg_lo_n = 16'd0; bg_hi_n = 16'd0; at_lo_n = 16'd0; at_hi_n = 16'd0;
                nt_byte_n = 8'd0; col_n = 6'd0;
            end
            oam_we = 1'b0; soam_we = 1'b0; pal_we = 1'b0;
        end
    end

    // ------------------------------------------------------------------ registers
    always @(posedge clk) begin
        ph <= ph_n; dot_r <= dot_n; line_r <= line_n; odd_r <= odd_n; skip_r <= skip_n;
        v <= v_n; t <= t_n; fx <= fx_n; w <= w_n; ctrl <= ctrl_n; mask <= mask_n;
        sh_bg <= sh_bg_n; sh_spr <= sh_spr_n; oam_addr <= oam_addr_n; io_latch <= io_latch_n;
        age_a <= age_a_n; age_b <= age_b_n; age_c <= age_c_n;
        vbl <= vbl_n; hit <= hit_n; ovf <= ovf_n; ireset <= ireset_n; supp <= supp_n; vbl_age <= vbl_age_n;
        rdbuf <= rdbuf_n; v_p1 <= v_p1_n; v_p2 <= v_p2_n;
        acc_prev <= acc_prev_n; acc_cnt <= acc_cnt_n; rd_hold <= rd_hold_n; a_l <= a_l_n; rw_l <= rw_l_n; din_l <= din_l_n;
        tx_req <= tx_req_n; tx_rw <= tx_rw_n; tx_addr <= tx_addr_n; tx_data <= tx_data_n; tx_state <= tx_state_n;
        ale_r <= ale_n; rd_r <= rd_nn; wr_r <= wr_nn; vdoe_r <= vdoe_n; vaddr_r <= vaddr_n; vdo_r <= vdo_n;
        la_addr_r <= la_addr_n; la_valid_r <= la_valid_n; la_cpu_r <= la_cpu_n; cpu_rd_r <= cpu_rd_n;
        ann_lo <= ann_lo_n; ann_hi <= ann_hi_n; la_vlast <= la_vlast_n;
        cap_kind <= cap_kind_n;
        nt_byte <= nt_byte_n; pt_lo_l <= pt_lo_n; pt_hi_l <= pt_hi_n; at_bits <= at_bits_n;
        bg_lo <= bg_lo_n; bg_hi <= bg_hi_n; at_lo <= at_lo_n; at_hi <= at_hi_n;
        spr_x <= spr_x_n; spr_lo <= spr_lo_n; spr_hi <= spr_hi_n; spr_at <= spr_at_n; spt_lo <= spt_lo_n;
        spr0_cur <= spr0_cur_n; spr0_next <= spr0_next_n;
        ev_mode <= ev_mode_n; ev_cpy <= ev_cpy_n; ev_first <= ev_first_n; ev_b <= ev_b_n;
        found <= found_n; sptr <= sptr_n; oam_bus <= oam_bus_n;
        idx1 <= idx1_n; idx2 <= idx2_n; col_r <= col_n;
        vevt_r <= vevt_n; reload_r <= reload_n; shift_r <= shift_n; oamrd_r <= oamrd_n; cap_data_r <= cap_data_n;
        hblank_r <= hblank_n; vblank_r <= vblank_n; hsync_r <= hsync_n; vsync_r <= vsync_n; csync_r <= csync_n;
        pixce_r <= pixce_n;
        if (dot_tick) begin soam_we_d <= soam_we; soam_wa_d <= soam_wa; soam_wd_d <= soam_wd; end
    end

    // ------------------------------------------------------------------ outputs
    /* verilator lint_off UNSIGNED */
    assign int_n   = ~(vbl & ctrl[7] & (vbl_age >= NMI_DELAY[1:0]));
    /* verilator lint_on UNSIGNED */
    assign vaddr   = vaddr_r;
    assign va      = ale_r ? vaddr_r : {vaddr_r[13:8], (vdoe_r ? vdo_r : 8'h00)};
    assign ale     = ale_r;
    assign rd_n    = rd_r;
    assign wr_n    = wr_r;
    assign vd_o    = vdo_r;
    assign vd_oe   = vdoe_r;
    assign col     = col_r;
    assign emph    = mask[7:5];
    assign dot     = dot_r;
    assign line    = line_r;
    assign hblank  = hblank_r;
    assign vblank  = vblank_r;
    assign hsync   = hsync_r;
    assign vsync   = vsync_r;
    assign csync   = csync_r;
    assign pix_ce  = pixce_r;
    assign la_addr  = la_addr_r;
    assign la_valid = la_valid_r;
    assign la_cpu   = la_cpu_r;
    assign cpu_rd   = cpu_rd_r;
    assign in_picture = (line_r < 9'd240) && (dot_r >= 9'd4) && (dot_r <= 9'd259);

`ifdef VERILATOR
    assign dbg_v = v;
    assign dbg_t = t;
    assign dbg_x = fx;
    assign dbg_w = w;
    assign dbg_vevt = vevt_r;
    assign dbg_reload = reload_r;
    assign dbg_shift = shift_r;
    assign dbg_oam_addr = oam_addr;
    assign dbg_oam_rd = oamrd_r;
    assign dbg_oam_bus = oam_bus;
    assign dbg_soam_we = soam_we_d;
    assign dbg_soam_wa = soam_wa_d;
    assign dbg_soam_wd = soam_wd_d;
    assign dbg_vbl = vbl;
    assign dbg_hit = hit;
    assign dbg_ovf = ovf;
    assign dbg_found = found;
    assign dbg_spr0_cur = spr0_cur;
    assign dbg_odd = odd_r;
    assign dbg_ctrl = ctrl;
    assign dbg_mask = mask;
    assign dbg_rdbuf = rdbuf;
    assign dbg_cap = cap_data_r;
    assign dbg_cap_kind = cap_kind;
    assign dbg_idx1 = idx1;
    assign dbg_skip = skip_r;
`endif

endmodule
`default_nettype wire
