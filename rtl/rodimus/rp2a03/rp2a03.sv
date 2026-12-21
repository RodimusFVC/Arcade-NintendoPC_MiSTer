//  Copyright (C) 2026 Rodimus
//  SPDX-License-Identifier: BSD-3-Clause
//
//  rp2a03 wrapper.  v2 (2026-12-18): adds OAM sprite DMA ($4014), written from NESdev DMA.wiki.
//  SUPERSET of v1: every v1 port and behaviour is unchanged until the CPU writes $4014 (v1 users never do).
//  New ports are at the END of the port list; v1 instantiations that name their ports keep working with the
//  three new outputs left open.
//
//  OAM DMA model (one step per `ce` = one CPU cycle):
//    - $4014 write latches the page and arms the unit.  The unit halts the CPU (RDY low) on the first READ
//      cycle at or after the cycle following the write (writes cannot be halted).
//    - get / put alternate every CPU cycle (cyc_put, reset to get; the real power-on alignment is random).
//      After the halt cycle the unit waits (alignment cycle) until the next GET, then 256 x { get from
//      {page,i} ; put to $2004 } = 513 / 514 cycles in total.
//    - During a get the 2A03 address bus is {page,i} (ext_a / ext_rw = read, byte comes back on ext_din);
//      during a put it is $2004 / write / the byte, so a board that decodes the PPU window from ext_a / ext_rw /
//      ext_dout needs nothing else.  oam_dma_we / oam_dma_d expose the same write for boards that prefer a strobe.
//    - DMC DMA has priority: its get cycle takes the bus and OAM DMA retries (costing one alignment cycle).
//      While OAM DMA runs, the DMC get is moved onto a get cycle (v1's fixed 4-cycle DMC sequence is kept when
//      OAM DMA is idle).
//  Not modelled: DMC-vs-register bus conflicts, the DMC abort / unexpected-DMA bugs.

module rp2a03 #(
    parameter logic PUT_INIT = 1'b0,    // cycle type at reset: 0 = get (default), 1 = put (real power-on alignment is random, DMA.wiki)
    parameter logic FC_IRQ_EARLY = 1'b0, // APU frame IRQ flag one CPU clock earlier (rp2a03_apu); 0 = v1 behaviour
    parameter logic DMC_DMA_DOC  = 1'b0, // 1: DMC DMA timing per DMA.wiki (load / reload halt cycle, 3 / 4 cycles); 0 = v2 behaviour
    parameter logic EXT_IRQ      = 1'b0  // 1: the irq_n input is wired-AND with the APU /IRQ (the real chip's /IRQ pin); 0 = ignored
)
(
    input  logic        clk,
    input  logic        reset,
    input  logic        ce,
    input  logic        nmi_n,

    output chip_pool_pkg::t65_i_t t65_i,
    input  chip_pool_pkg::t65_o_t t65_o,

    output logic [15:0] ext_a,
    output logic        ext_rw,         // 1 = read
    output logic  [7:0] ext_dout,
    input  logic  [7:0] ext_din,

    output logic [15:0] aux_a,
    output logic [15:0] aux_b,

    // ---- v2: OAM DMA (end of the port list) ----
    output logic        oam_dma_busy,   // CPU halted by OAM DMA (armed or running)
    output logic        oam_dma_we,     // put cycle: byte on oam_dma_d goes to $2004 (same cycle as ext_a == $2004, ext_rw == 0)
    output logic  [7:0] oam_dma_d,

    // ---- external /IRQ pin (2026-12-19, end of the port list; used only with EXT_IRQ = 1) ----
    input  logic        irq_n
);

logic        dmc_req, dmc_ack;
logic [15:0] dmc_addr;
logic  [7:0] apu_dout;
logic        apu_sel, apu_irq_n;
logic  [1:0] dma_st = 2'd0;
logic        dmc_load_start;
wire         dma_fetch = dma_st == 2'd3;

// ---------------------------------------------------------------- OAM DMA state
logic        cyc_put  = PUT_INIT;           // type of the current CPU cycle (0 = get, 1 = put)
logic  [7:0] oam_page = 8'd0;
logic        oam_pend = 1'b0;           // $4014 written, CPU not yet halted
logic        oam_run  = 1'b0;           // CPU halted, copying
logic        oam_have = 1'b0;           // a byte was fetched on the get, waiting for the put
logic  [7:0] oam_cnt  = 8'd0;
logic  [7:0] oam_byte = 8'd0;

wire oam_wr4014 = ce && !t65_o.rw && t65_o.a == 16'h4014;
wire oam_halt   = oam_pend && t65_o.rw;                       // halt cycle (CPU read cycle with the unit armed)
wire oam_get    = oam_run && !dma_fetch && !cyc_put && !oam_have;
wire oam_put    = oam_run && !dma_fetch &&  cyc_put &&  oam_have;

assign ext_a    = dma_fetch ? dmc_addr : oam_get ? {oam_page, oam_cnt} : oam_put ? 16'h2004 : t65_o.a;
assign ext_rw   = dma_fetch ? 1'b1     : oam_get ? 1'b1                : oam_put ? 1'b0     : t65_o.rw;
assign ext_dout = oam_put ? oam_byte : t65_o.dout;

assign oam_dma_busy = oam_pend || oam_run;
assign oam_dma_we   = oam_put;
assign oam_dma_d    = oam_byte;

// ---------------------------------------------------------------- DMC DMA halt scheduling (DMC_DMA_DOC = 1)
// DMA.wiki 'DMC DMA': two kinds of request.
//  load   ($4015 write starts a sample, buffer empty): halt attempt on the GET cycle of the 2nd following APU cycle = the 4th CPU cycle
//         after a write on a get, the 3rd after a write on a put (wiki example 'Load DMA').
//  reload (buffer emptied by the output unit): the first halt attempt is on a PUT cycle.
//  A failed halt (the CPU is writing; the CPU only halts on reads, 'Behavior') retries on every following CPU cycle.
logic        ld_arm  = 1'b0;                // a load DMA is waiting for its scheduled cycle
logic  [2:0] ld_wait = 3'd0;                // CPU cycles left until the load halt attempt (0 = attempt / retry now)
logic        rl_try  = 1'b0;                // the reload attempt cycle (put) has passed: retry on any cycle
wire         dmc_att = dmc_req && t65_o.rw && (ld_arm ? ld_wait == 3'd0 : (cyc_put || rl_try));
wire         dmc_go  = DMC_DMA_DOC ? dmc_att : (dmc_req && t65_o.rw);

always_ff @(posedge clk) begin
    if (reset) begin ld_arm <= 1'b0; ld_wait <= 3'd0; rl_try <= 1'b0; end
    else if (ce) begin
        if (ld_wait != 3'd0) ld_wait <= ld_wait - 3'd1;
        if (dmc_req && !ld_arm && cyc_put) rl_try <= 1'b1;
        if (!t65_o.rw && t65_o.a == 16'h4015 && !t65_o.dout[4]) ld_arm <= 1'b0;   // sample stopped before its DMA
        if (dma_fetch) begin ld_arm <= 1'b0; rl_try <= 1'b0; end                  // the get happened
        if (dmc_load_start) begin
            ld_arm  <= 1'b1;
            ld_wait <= cyc_put ? 3'd2 : 3'd3;       // value seen N-k cycles after the write; attempt when it reads 0 (N = 3 on a put, 4 on a get)
        end
    end
end

rp2a03_apu #(.FC_IRQ_EARLY(FC_IRQ_EARLY)) apu
(
    .clk(clk), .reset(reset), .ce(ce),
    .addr(t65_o.a), .rw(t65_o.rw), .din(t65_o.dout), .dout(apu_dout), .sel_4015(apu_sel), .irq_n(apu_irq_n),
    .dmc_req(dmc_req), .dmc_addr(dmc_addr), .dmc_ack(dmc_ack), .dmc_data(ext_din),
    .aux_a(aux_a), .aux_b(aux_b), .dmc_load_start(dmc_load_start)
);

always_ff @(posedge clk) begin
    if (reset) dma_st <= 2'd0;
    else if (ce) case (dma_st)
        2'd0: if (dmc_go) dma_st <= 2'd1;
        // OAM DMA running: the DMC get must land on a GET cycle, so the alignment state is skipped when the
        // dummy cycle was a put (the next cycle is already a get).  OAM DMA idle: v1's fixed 4 cycles.
        // DMC_DMA_DOC: dummy cycle, then an alignment cycle only if the next cycle is not a get (DMA.wiki 'DMC DMA'): 3 or 4 cycles.
        2'd1: dma_st <= ((DMC_DMA_DOC || oam_run) && cyc_put) ? 2'd3 : 2'd2;
        default: dma_st <= dma_st + 2'd1;
    endcase
end
assign dmc_ack = ce && dma_fetch;

always_ff @(posedge clk) begin
    if (reset) begin
        cyc_put <= PUT_INIT; oam_pend <= 1'b0; oam_run <= 1'b0; oam_have <= 1'b0;
        oam_cnt <= 8'd0; oam_byte <= 8'd0; oam_page <= 8'd0;
    end else if (ce) begin
        cyc_put <= ~cyc_put;
        if (oam_wr4014) begin
            oam_page <= t65_o.dout;           // a second write before the halt (RMW) replaces the page
            oam_pend <= 1'b1;
            oam_cnt  <= 8'd0;
        end else if (oam_halt && !oam_run) begin
            oam_pend <= 1'b0;
            oam_run  <= 1'b1;
        end
        if (oam_get) begin
            oam_byte <= ext_din;
            oam_have <= 1'b1;
        end
        if (oam_put) begin
            oam_have <= 1'b0;
            oam_cnt  <= oam_cnt + 8'd1;
            if (oam_cnt == 8'hFF) oam_run <= 1'b0;
        end
    end
end

assign t65_i.res_n  = ~reset;
assign t65_i.enable = ce;
assign t65_i.rdy    = dma_st == 2'd0 && !dmc_go && !oam_run && !oam_halt;
assign t65_i.irq_n  = apu_irq_n & (irq_n | ~EXT_IRQ);    // /IRQ is open-collector on the real chip: wired-AND
assign t65_i.nmi_n  = nmi_n;
assign t65_i.di     = apu_sel ? apu_dout : ext_din;

endmodule
