//============================================================================
//  ddr_row_cache.sv - on-chip cache of ddr_rom rows for a reader that cannot wait
//  Copyright (C) 2026 Rodimus
//
//  For a client whose reads have a fixed deadline (a PPU's pattern fetches, a video chip's tile reads) while a DDR3
//  row can come back later than the client's look-ahead. Rows (8 bytes, index-0 byte address >> 3, 2^RB rows) are
//  kept in a direct-mapped cache of 2^IW rows and filled through one rom_rows client by
//    - demand: ann_valid with ann_ix = the byte address of a coming read (the caller's look-ahead), when its row is
//      not cached;
//    - need: rd_need = the caller is waiting on rd_ix (its read missed, e.g. a bank switched after the
//      announcement): that row is looked up and fetched ahead of everything else;
//    - sweep: a background walk over 2^SWB rows: sw_row out, the caller maps it to sw_ix (e.g. the rows its read
//      window covers through the current bank registers), so a bank switch is loaded ahead of most first uses.
//  Placement: row[IW-1:0] ^ row[RB-1:IW]; tag = row[RB-1:IW] + a valid bit (RB - IW <= 7). Reset clears the tags
//  (2^IW clocks; a new game's rows sit at the same addresses). rd_q / rd_hit follow rd_ix by one clock, as a RAM
//  pool block; on a miss rd_q is stale and the caller decides.
//  A fill clears the row's tag, writes its 8 bytes, then sets the tag, so a half-written row is never a hit; a read of
//  the index a fill writes in that clock (cross-port, undefined on M10K) is not a hit either.
//  RAM pool blocks (the dispatcher supplies them): pr[0] = data, 2^(IW+3) bytes; pr[1] = tags, 2^IW bytes.
//
//  Redistribution and use in source and synthesized forms, with or without modification, are permitted
//  provided that the above copyright notice is retained. THIS SOFTWARE IS PROVIDED "AS IS" WITHOUT WARRANTY.
//============================================================================
module ddr_row_cache #(
    parameter int IW  = 11,                      // cache rows = 2^IW
    parameter int RB  = 18,                      // row-number bits of the cached image (18 = 2 MB)
    parameter int SWB = 10                       // sweep length = 2^SWB rows
)
(
    input  logic           clk,
    input  logic           reset,
    input  logic           en,                   // 0: idle (no demand, no sweep, rd_hit low)
    input  logic           ann_valid,
    input  logic    [24:0] ann_ix,
    input  logic    [24:0] rd_ix,
    input  logic           rd_need,              // the caller waits on rd_ix
    output logic [SWB-1:0] sw_row,
    input  logic    [24:0] sw_ix,
    output logic     [7:0] rd_q,
    output logic           rd_hit,
    output logic           rr_req,
    output logic    [24:0] rr_addr,
    input  logic           rr_gnt,
    input  logic           rr_rdy,
    input  logic    [63:0] rr_q,
    output ram_pool_pkg::pram_i_t [1:0] pr_i,
    input  ram_pool_pkg::pram_o_t [1:0] pr_o
);

localparam int TW = RB - IW;                     // tag bits

function automatic logic [IW-1:0] idx_of(input logic [RB-1:0] r);
    logic [IW-1:0] h;
    h = '0;
    h[TW-1:0] = r[RB-1:IW];
    idx_of = r[IW-1:0] ^ h;
endfunction

function automatic logic [7:0] tag_of(input logic [RB-1:0] r);
    logic [7:0] t;
    t = 8'd0;
    t[TW-1:0] = r[RB-1:IW];
    t[7] = 1'b1;
    tag_of = t;
endfunction

//----------------------------------------------------------------------------------------------- tag clear in reset
logic [IW:0] clr = '0;                           // [IW] = done
wire         ready = clr[IW];
always_ff @(posedge clk) begin
    if (reset)       clr <= '0;
    else if (!ready) clr <= clr + 1'd1;
end

//----------------------------------------------------------------------------------------------- PPU read (port A)
wire [RB-1:0] rd_row = rd_ix[RB+2:3];
logic [7:0] rd_tag_q = 8'd0;
always_ff @(posedge clk) rd_tag_q <= tag_of(rd_row);

assign pr_i[0].a_addr = 16'({idx_of(rd_row), rd_ix[2:0]});
assign pr_i[0].a_d    = 8'd0;
assign pr_i[0].a_we   = 1'b0;
assign pr_i[1].a_addr = 16'(idx_of(rd_row));
assign pr_i[1].a_d    = 8'd0;
assign pr_i[1].a_we   = 1'b0;

//----------------------------------------------------------------------------------------------- queues
// dq: demand rows to request; sp: one sweep row to request; rq: the request waiting for its gnt;
// fq: requested rows in answer order (rom_rows answers in request order), their data once arrived
logic [3:0][RB-1:0] dq_row;
logic [3:0]       dq_v;
logic [1:0]       dq_wp, dq_rp;
logic             sp_v;
logic [RB-1:0]    sp_row;
logic             rq_wait, rq_pulse;
logic [RB-1:0]    rq_row;
logic [3:0][RB-1:0] fq_row;
logic [3:0][63:0] fq_d;
logic [3:0]       fq_v, fq_got;
logic [1:0]       fq_wp, fq_rp, fq_ap;
logic [3:0]       fph;                           // fill step: 0 tag clear, 1-8 bytes 0-7, 9 tag set

function automatic logic queued(input logic [RB-1:0] r, input logic [3:0][RB-1:0] dr, input logic [3:0] dv,
                                input logic spv, input logic [RB-1:0] spr, input logic rqw, input logic [RB-1:0] rqr,
                                input logic [3:0][RB-1:0] fr, input logic [3:0] fv);
    integer i;
    queued = (spv && spr == r) || (rqw && rqr == r);
    for (i = 0; i < 4; i = i + 1)
        if ((dv[i] && dr[i] == r) || (fv[i] && fr[i] == r)) queued = 1'b1;
endfunction

//----------------------------------------------------------------------------------------------- lookups (tag port B)
logic          la_p;
logic [RB-1:0] la_row_p;
logic [SWB-1:0] sw;
logic        lk_v, lk_sw;
logic [RB-1:0] lk_row;
wire  [RB-1:0] sw_rw = sw_ix[RB+2:3];
wire         fill_go = ready && fq_v[fq_rp] && fq_got[fq_rp];
wire         tag_wr  = fill_go && (fph == 4'd0 || fph == 4'd9);
wire         dat_wr  = fill_go && fph != 4'd0 && fph != 4'd9;
wire [2:0]   fb      = 3'(fph - 4'd1);           // byte written in steps 1-8
wire         lk_la   = ready && en && !tag_wr && la_p;
`ifdef DDR_ROW_CACHE_NO_SWEEP
wire         lk_swp  = 1'b0;                                       // test knob: demand fills only
`else
wire         lk_swp  = ready && en && !tag_wr && !la_p && !lk_v && !sp_v;
`endif
wire  [RB-1:0] lk_next = lk_la ? la_row_p : sw_rw;
wire         lk_miss = lk_v && pr_o[1].b_q != tag_of(lk_row);
wire         lk_new  = lk_miss && !queued(lk_row, dq_row, dq_v, sp_v, sp_row, rq_wait, rq_row, fq_row, fq_v);

assign sw_row = sw;

// a fill write (tag or data) to the index port A reads in this clock: that read is undefined, so not a hit
logic rd_coll_q = 1'b0;
always_ff @(posedge clk) rd_coll_q <= fill_go && idx_of(fq_row[fq_rp]) == idx_of(rd_row);
assign rd_q   = pr_o[0].a_q;
assign rd_hit = en && ready && !rd_coll_q && pr_o[1].a_q == rd_tag_q;

assign pr_i[0].b_addr = 16'({idx_of(fq_row[fq_rp]), fb});
assign pr_i[0].b_d    = fq_d[fq_rp][{fb, 3'b000} +: 8];
assign pr_i[0].b_we   = dat_wr;
assign pr_i[1].b_addr = !ready ? 16'(clr[IW-1:0]) : tag_wr ? 16'(idx_of(fq_row[fq_rp])) : 16'(idx_of(lk_next));
assign pr_i[1].b_d    = (!ready || fph == 4'd0) ? 8'd0 : tag_of(fq_row[fq_rp]);
assign pr_i[1].b_we   = !ready || tag_wr;

wire issue_dq = !rq_wait && !rq_pulse && fq_v != 4'hF && dq_v[dq_rp];
wire issue_sp = !rq_wait && !rq_pulse && fq_v != 4'hF && !dq_v[dq_rp] && sp_v;

always_ff @(posedge clk) begin
    if (reset) begin
        dq_v <= 4'd0; dq_wp <= 2'd0; dq_rp <= 2'd0; sp_v <= 1'b0; rq_wait <= 1'b0; rq_pulse <= 1'b0;
        fq_v <= 4'd0; fq_got <= 4'd0; fq_wp <= 2'd0; fq_rp <= 2'd0; fq_ap <= 2'd0; fph <= 4'd0;
        la_p <= 1'b0; sw <= '0; lk_v <= 1'b0; lk_sw <= 1'b0;
    end else begin
        // ---- announcements
        if (rd_need && en) begin la_p <= 1'b1; la_row_p <= rd_row; end
        else if (ann_valid && en) begin la_p <= 1'b1; la_row_p <= ann_ix[RB+2:3]; end
        else if (lk_la) la_p <= 1'b0;
        // ---- lookup: issue, then result one clock later
        lk_v <= lk_la || lk_swp;
        lk_sw <= !lk_la;
        lk_row <= lk_next;
        if (lk_v) begin
            if (!lk_sw) begin
                if (lk_new && !dq_v[dq_wp]) begin dq_row[dq_wp] <= lk_row; dq_v[dq_wp] <= 1'b1; dq_wp <= dq_wp + 2'd1; end
            end else begin
                if (lk_new) begin sp_row <= lk_row; sp_v <= 1'b1; end
                sw <= sw + 1'd1;
            end
        end
        // ---- request: one waiting for gnt, at most 4 requested and not yet written
        rq_pulse <= 1'b0;
        if (issue_dq) begin
            rq_row <= dq_row[dq_rp]; dq_v[dq_rp] <= 1'b0; dq_rp <= dq_rp + 2'd1; rq_wait <= 1'b1; rq_pulse <= 1'b1;
        end else if (issue_sp) begin
            rq_row <= sp_row; sp_v <= 1'b0; rq_wait <= 1'b1; rq_pulse <= 1'b1;
        end
        if (rr_gnt && rq_wait) begin
            rq_wait <= 1'b0;
            fq_row[fq_wp] <= rq_row; fq_v[fq_wp] <= 1'b1; fq_got[fq_wp] <= 1'b0; fq_wp <= fq_wp + 2'd1;
        end
        if (rr_rdy) begin fq_d[fq_ap] <= rr_q; fq_got[fq_ap] <= 1'b1; fq_ap <= fq_ap + 2'd1; end
        // ---- fill: tag clear, 8 data bytes, tag set
        if (fill_go) begin
            fph <= (fph == 4'd9) ? 4'd0 : fph + 4'd1;
            if (fph == 4'd9) begin fq_v[fq_rp] <= 1'b0; fq_rp <= fq_rp + 2'd1; end
        end
    end
end

assign rr_req  = rq_pulse;
assign rr_addr = 25'({rq_row, 3'b000});

endmodule
