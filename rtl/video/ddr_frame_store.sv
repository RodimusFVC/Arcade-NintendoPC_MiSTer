//============================================================================
//  ddr_frame_store.sv - pause freeze and CRT Flip for a picture generated in raster order, through DDR3
//  Copyright (C) 2026 Rodimus
//
//  For boards that cannot repeat or mirror a frame themselves (a PPU whose picture depends on the CPU's mid-frame
//  writes: scroll splits, CHR bank switches; raster generators whose lines follow from the previous line). Every
//  frame's visible W x H pixels are written to DDR3 (two buffers from FB_BASE, 2^15 words each with S = 1, 2^16
//  with S = 2; two 32-bit {0, R, G, B} pixels per 64-bit word); a frame becomes "complete" when its last line is
//  written. S = 2: two screens on one timing (din / din2 on the same raster, e.g. a two-monitor board from one
//  crystal): one word holds pixel x of both screens (screen 1 low, screen 2 high), both are frozen / flipped together,
//  each mirrored in its own frame.
//  At the start of each input vblank, freeze / flip set the mode of the next frame:
//    neither        dout = din (one ce_pix register, no frame delay); frames are still written
//    flip           dout = the last complete frame turned 180 degrees (one frame late)
//    freeze         writes stop; dout = the last complete frame (turned 180 degrees with flip), every frame
//  Stored lines are read one line ahead into a two-line buffer; line 0 is read in vblank after the last line's write.
//  Timing stays the input's (hbl / vbl / hs / vs out = in, one ce_pix register). The visible area starts at the
//  first ce_pix with hbl_in and vbl_in low; ce_pix must be at least 2 clk apart. W even, W <= 256; LW = W / 2
//  words per line (S = 1) or W (S = 2), in bursts of 64 words at most (LW a multiple of the burst count).
//  DDRAM: one burst client (ddr_arb client A: a_we bursts with a_addr held at the burst base, a_rd pulses).
//
//  Redistribution and use in source and synthesized forms, with or without modification, are permitted
//  provided that the above copyright notice is retained. THIS SOFTWARE IS PROVIDED "AS IS" WITHOUT WARRANTY.
//============================================================================
module ddr_frame_store #(
    parameter int        W       = 256,          // visible pixels per line
    parameter int        H       = 240,          // visible lines (<= 256)
    parameter [31:0]     FB_BASE = 32'h3A000000, // DDR3 byte address, 512 KB used (S = 2: 1 MB), 8-byte aligned
    parameter int        S       = 1             // screens on this timing: 1 or 2 (din2 / dout2)
)
(
    input  logic        clk,
    input  logic        reset,
    input  logic        ce_pix,
    input  logic        freeze,
    input  logic        flip,
    input  logic [23:0] din,
    input  logic [23:0] din2,                    // S = 2: screen 2 (same raster)
    input  logic        hbl_in,
    input  logic        vbl_in,
    input  logic        hs_in,
    input  logic        vs_in,
    output logic [23:0] dout,
    output logic [23:0] dout2,
    output logic        hbl_out,
    output logic        vbl_out,
    output logic        hs_out,
    output logic        vs_out,
    output logic        a_rd,
    output logic        a_we,
    output logic  [7:0] a_burstcnt,
    output logic [28:0] a_addr,
    output logic [63:0] a_din,
    output logic  [7:0] a_be,
    input  logic        a_busy,
    input  logic [63:0] a_dout,
    input  logic        a_dout_ready
);

localparam int LW   = (S == 2) ? W : W / 2;      // 64-bit words per line
localparam int NB   = (LW + 63) / 64;            // bursts per line
localparam int BL   = LW / NB;                   // words per burst
localparam int BUFW = (S == 2) ? 65536 : 32768;  // words per buffer
localparam [28:0] BASE_W = 29'(FB_BASE >> 3);

//----------------------------------------------------------------------------------------------- line buffers
function automatic logic [8:0] lb_addr(input logic h, input logic [8:0] w);    // half h, word w
    lb_addr = h ? 9'(LW) + w : w;
endfunction
// wlb: input lines (two halves), rlb: stored lines for output (two halves); one word = two pixels
localparam int LBA = $clog2(2 * LW);            // line buffer address bits
logic [63:0] wlb [0:2*LW-1];
logic [63:0] rlb [0:2*LW-1];
logic  [8:0] wlb_ra, rlb_ra, rlb_wa;
logic  [8:0] wlb_wa;
logic [63:0] wlb_wd, wlb_q, rlb_q;
logic        wlb_we, rlb_we;
always_ff @(posedge clk) begin
    if (wlb_we) wlb[wlb_wa[LBA-1:0]] <= wlb_wd;
    wlb_q <= wlb[wlb_ra[LBA-1:0]];
end
always_ff @(posedge clk) begin
    if (rlb_we) rlb[rlb_wa[LBA-1:0]] <= a_dout;
    rlb_q <= rlb[rlb_ra[LBA-1:0]];
end

//----------------------------------------------------------------------------------------------- input raster
logic [8:0]  ix = 9'd0, iy = 9'd0;
logic        hb_q = 1'b1, vb_q = 1'b1;
logic [23:0] px_lo = 24'd0;
wire         vis        = !hbl_in && !vbl_in;
wire         line_end   = ce_pix && hbl_in && !hb_q && ix != 9'd0;      // a line with visible pixels ended
wire         frame_end  = ce_pix && vbl_in && !vb_q;
wire         line_start = ce_pix && vis && ix == 9'd0;
wire  [8:0]  lines_now  = iy + (line_end ? 9'd1 : 9'd0);

//----------------------------------------------------------------------------------------------- frame state, jobs
logic        wr_on = 1'b0;                       // this input frame is written
logic        wbuf = 1'b0, lbuf = 1'b0, have = 1'b0;   // buffer written now, last complete buffer, one exists
logic        st = 1'b0, fl = 1'b0;               // output frame: from the store, mirrored
logic        wj = 1'b0, rj = 1'b0;               // pending write line / read line
logic [8:0]  wj_y = 9'd0, rj_y = 9'd0;
logic        wj_h = 1'b0, wj_b = 1'b0, rj_h = 1'b0;   // line-buffer half, frame buffer of the write
logic [1:0]  ph = 2'd0;                          // 0 idle, 1 write prefetch, 2 write, 3 read
logic [8:0]  bt = 9'd0;                          // word of the line written
logic [8:0]  fill = 9'd0;                        // words of the line read back
logic [1:0]  nbi = 2'd0;                         // burst of the line
logic        rd_iss = 1'b0;                      // every read burst of the line issued

wire  [8:0]  src_y = fl ? 9'(H - 1) - rj_y : rj_y;
wire         w_acc = ph == 2'd2 && !a_busy;

assign wlb_wa = lb_addr(iy[0], (S == 2) ? ix : 9'(ix[8:1]));
assign wlb_wd = (S == 2) ? {8'd0, din2, 8'd0, din} : {8'd0, din, 8'd0, px_lo};
assign wlb_we = ce_pix && vis && (ix[0] || S == 2) && wr_on;
assign wlb_ra = lb_addr(wj_h, bt + (w_acc ? 9'd1 : 9'd0));

always_ff @(posedge clk) begin
    if (reset) begin
        ix <= 9'd0; iy <= 9'd0; wr_on <= 1'b0; wbuf <= 1'b0; have <= 1'b0; st <= 1'b0; fl <= 1'b0;
        wj <= 1'b0; rj <= 1'b0; ph <= 2'd0;
    end else begin
        // ---- DDRAM jobs: a pending write first (line 0's read must follow the last line's write)
        case (ph)
            2'd0: if (wj) begin ph <= 2'd1; bt <= 9'd0; nbi <= 2'd0; end
                  else if (rj && st) begin ph <= 2'd3; fill <= 9'd0; nbi <= 2'd0; rd_iss <= 1'b0; end
                  else if (rj) rj <= 1'b0;
            2'd1: ph <= 2'd2;                                     // wlb_q holds word 0 now
            2'd2: if (!a_busy) begin
                      bt <= bt + 9'd1;
                      if ((bt + 9'd1) % 9'(BL) == 9'd0) nbi <= nbi + 2'd1;
                      if (bt + 9'd1 == 9'(LW)) begin ph <= 2'd0; wj <= 1'b0; end
                  end
            default: begin
                if (a_rd && !a_busy) begin
                    if (32'(nbi) + 1 < NB) nbi <= nbi + 2'd1; else rd_iss <= 1'b1;
                end
                if (a_dout_ready) fill <= fill + 9'd1;
                if (rd_iss && fill == 9'(LW)) begin ph <= 2'd0; rj <= 1'b0; end
            end
        endcase
        // ---- input raster (after the jobs: a new job set in this clock wins over a job's clear)
        if (ce_pix) begin
            hb_q <= hbl_in; vb_q <= vbl_in;
            if (vis) begin
                if (!ix[0]) px_lo <= din;
                ix <= ix + 9'd1;
            end
            if (hbl_in) ix <= 9'd0;
            if (line_end) begin
                iy <= iy + 9'd1;
                if (wr_on) begin wj <= 1'b1; wj_y <= iy; wj_h <= iy[0]; wj_b <= wbuf; end
            end
            if (line_start && iy + 9'd1 < 9'(H)) begin rj <= 1'b1; rj_y <= iy + 9'd1; rj_h <= ~iy[0]; end
            if (frame_end) begin
                iy <= 9'd0;
                if (wr_on && lines_now == 9'(H)) begin lbuf <= wbuf; wbuf <= ~wbuf; have <= 1'b1; end
                wr_on <= !freeze;
                st <= (freeze || flip) && (have || (wr_on && lines_now == 9'(H)));
                fl <= flip;
                rj <= 1'b1; rj_y <= 9'd0; rj_h <= 1'b0;
            end
        end
    end
end

assign a_we       = ph == 2'd2;
assign a_rd       = ph == 2'd3 && !rd_iss;
assign a_burstcnt = 8'(BL);
assign a_be       = 8'hFF;
assign a_din      = wlb_q;
assign a_addr     = (ph == 2'd3) ? BASE_W + (lbuf ? 29'(BUFW) : 29'd0) + 29'(src_y) * 29'(LW) + 29'(nbi) * 29'(BL)
                                 : BASE_W + (wj_b ? 29'(BUFW) : 29'd0) + 29'(wj_y) * 29'(LW) + 29'(nbi) * 29'(BL);

assign rlb_we = ph == 2'd3 && a_dout_ready;
assign rlb_wa = lb_addr(rj_h, fill);

//----------------------------------------------------------------------------------------------- output
// the pixel at ix of line iy comes from line half iy[0], word / pixel of x (mirrored with fl)
wire [8:0] ox = fl ? 9'(W - 1) - ix : ix;
assign rlb_ra = lb_addr(iy[0], (S == 2) ? ox : 9'(ox[8:1]));
always_ff @(posedge clk) if (ce_pix) begin
    dout    <= (st && vis) ? ((ox[0] && S == 1) ? rlb_q[55:32] : rlb_q[23:0]) : din;   // bits 63:56 / 31:24 stay 0
    dout2   <= (st && vis && S == 2) ? rlb_q[55:32] : din2;
    hbl_out <= hbl_in;
    vbl_out <= vbl_in;
    hs_out  <= hs_in;
    vs_out  <= vs_in;
end

endmodule
