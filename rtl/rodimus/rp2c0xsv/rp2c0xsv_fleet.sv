// rp2c0xsv_fleet: rp2c0xsv + rp2c0xsv_rgb on the fleet's chip_pool_pkg bus types (rp2c0x_i_t / rp2c0x_o_t,
// proposal in verify/pool_type_proposal.sv).  Own design 2026-12-18, Copyright (C) 2026 Rodimus, MIT licence (../LICENSE).
// Parameters are the PPU's (MODEL 0..6, PHASE, WARMUP, ...); only MODEL / MODEL_RT / PHASE / WARMUP are exposed here.
module rp2c0xsv_fleet #(
    parameter integer MODEL  = 1,
    parameter integer MODEL_RT = 0,    // 1: PPU type from i.model (latched in reset): one rbf, many PPU types
    parameter integer PHASE  = 0,
    parameter integer WARMUP = 1
) (
    input  logic                       clk,
    input  chip_pool_pkg::rp2c0x_i_t   i,
    output chip_pool_pkg::rp2c0x_o_t   o
);
    logic [8:0] dot, line;
    logic [5:0] col;
    logic [2:0] emph;
    /* verilator lint_off PINCONNECTEMPTY */
    rp2c0xsv #(.MODEL(MODEL), .MODEL_RT(MODEL_RT), .PHASE(PHASE), .WARMUP(WARMUP)) u_ppu (
        .clk(clk), .ce_m(i.ce_m), .rst_n(i.rst_n), .por(i.por), .model_rt(i.model),
        .cs(i.cs), .a(i.a), .rw(i.rw), .m2(i.m2), .din(i.din), .dout(o.dout), .int_n(o.int_n),
        .va(o.va), .ale(o.ale), .rd_n(o.rd_n), .wr_n(o.wr_n), .vd_o(o.vd_o), .vd_i(i.vd_i), .vd_oe(o.vd_oe), .vaddr(o.vaddr),
        .col(col), .emph(emph), .dot(dot), .line(line),
        .hblank(o.hblank), .vblank(o.vblank), .hsync(o.hsync), .vsync(o.vsync), .csync(o.csync),
        .pix_ce(o.pix_ce), .in_picture(o.in_picture),
        .la_addr(o.la_addr), .la_valid(o.la_valid), .la_cpu(o.la_cpu), .cpu_rd(o.cpu_rd)
`ifdef VERILATOR
        , .dbg_v(), .dbg_t(), .dbg_x(), .dbg_w(), .dbg_vevt(), .dbg_reload(), .dbg_shift(), .dbg_oam_addr(), .dbg_oam_rd(),
        .dbg_oam_bus(), .dbg_soam_we(), .dbg_soam_wa(), .dbg_soam_wd(), .dbg_vbl(), .dbg_hit(), .dbg_ovf(), .dbg_found(),
        .dbg_spr0_cur(), .dbg_odd(), .dbg_ctrl(), .dbg_mask(), .dbg_rdbuf(), .dbg_cap(), .dbg_cap_kind(), .dbg_idx1(), .dbg_skip()
`endif
    );
    /* verilator lint_on PINCONNECTEMPTY */
    rp2c0xsv_rgb #(.MODEL(MODEL)) u_rgb (
        .clk(clk), .pal_we(i.pal_we), .pal_a(i.pal_a), .pal_d(i.pal_d), .col(col), .emph(emph),
        .r(o.r), .g(o.g), .b(o.b), .r8(o.r8), .g8(o.g8), .b8(o.b8)
    );
    assign o.col  = col;
    assign o.emph = emph;
    assign o.dot  = dot;
    assign o.line = line;
endmodule
