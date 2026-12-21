//============================================================================
//  board_template.sv - NintendoPC board template (NOT in files.qip, never compiled).
//  Copyright (C) 2026 Rodimus
//
//  Boards never instantiate a CPU, sound chip, ROM store or board RAM. Drive the pool ports. Copy this file to start a board.
//  Pools: rtl/nintendopc_dispatcher.sv (chip_pool_pkg slots, Shared ROM blocks, Shared RAM pool rpool, block map there).
//  Boards go in rtl/boards/<board>/; replace the board's tie-off in the dispatcher. Keep only the slots the board uses.
//  ROM: rom0 / rom1 = the packed store's two read ports (20-bit byte address); rom_layout = 15 roles x (base, length)
//  from the game-ID block (tools/gen_mra.py ROLES); a region's byte n is at base + n.
//  PPU slots (missing chip) are added here once the chip and its chip_pool_pkg type exist.
//  CRT Flip is mandatory: crt_flip mirrors the picture 180 degrees inside the board (HDMI follows).
//============================================================================

module board_template
(
    input  logic        clk,
    input  logic        reset,
    input  logic        pause,
    input  logic  [7:0] core_byte,
    input  logic  [7:0] game_flags2,
    output logic        ce_pix,

    input  logic [63:0] in_ports,

    input  logic [719:0] rom_layout,
    output logic [19:0] rom0_a,
    input  logic  [7:0] rom0_d,
    output logic [19:0] rom1_a,
    input  logic  [7:0] rom1_d,

    output chip_pool_pkg::t65_i_t     t65_0_i,
    input  chip_pool_pkg::t65_o_t     t65_0_o,
    output chip_pool_pkg::rp2a03_i_t  rp2a03_0_i,
    input  chip_pool_pkg::rp2a03_o_t  rp2a03_0_o,
    output chip_pool_pkg::rp2a03_i_t  rp2a03_1_i,
    input  chip_pool_pkg::rp2a03_o_t  rp2a03_1_o,
    output chip_pool_pkg::z80r_i_t    z80_0_i,
    input  chip_pool_pkg::z80r_o_t    z80_0_o,
    output chip_pool_pkg::sn76489_i_t sn76489_0_i,
    input  chip_pool_pkg::sn76489_o_t sn76489_0_o,
    output chip_pool_pkg::sn76489_i_t sn76489_1_i,
    input  chip_pool_pkg::sn76489_o_t sn76489_1_o,

    output ram_pool_pkg::pram_i_t [6:0] pr_i,
    input  ram_pool_pkg::pram_o_t [6:0] pr_o,

    // DDR3 index-0 image (top level ROM_DDR = 1): rows through the dispatcher's rom_rows (clients: [0] CPU slot 0
    // PRG, [1] CPU slot 1 PRG; PPU slots 0 / 1 CHR = rr_ppu_*), bytes on ddr_byte_*
    output logic  [1:0]       rr_req,
    output logic  [1:0][24:0] rr_addr,
    output logic  [1:0]       rr_ppu_req,
    output logic  [1:0][24:0] rr_ppu_addr,
    input  logic  [3:0]       rr_gnt,
    input  logic  [3:0]       rr_rdy,
    input  logic [63:0]       rr_q,
    output logic        ddr_byte_en,
    output logic [24:0] ddr_byte_addr,
    input  logic  [7:0] ddr_byte_q,
    input  logic        ddr_byte_rdy,

    input  logic        crt_flip,
    input  logic  [3:0] h_adj,
    input  logic  [3:0] v_adj,

    output logic  [7:0] video_r,
    output logic  [7:0] video_g,
    output logic  [7:0] video_b,
    output logic        video_hs,
    output logic        video_vs,
    output logic        video_hblank,
    output logic        video_vblank,

    output logic signed [15:0] audio_l,
    output logic signed [15:0] audio_r,

    input  logic [15:0] hs_address,
    input  logic  [7:0] hs_data_in,
    output logic  [7:0] hs_data_out,
    input  logic        hs_write
);

assign ce_pix        = 1'b0;
assign rom0_a        = '0;
assign rom1_a        = '0;
assign t65_0_i       = '0;
assign rp2a03_0_i    = '0;
assign rp2a03_1_i    = '0;
assign z80_0_i       = '0;
assign sn76489_0_i   = '0;
assign sn76489_1_i   = '0;
assign pr_i          = '0;
assign video_r       = 8'd0;
assign video_g       = 8'd0;
assign video_b       = 8'd0;
assign video_hs      = 1'b0;
assign video_vs      = 1'b0;
assign video_hblank  = 1'b1;
assign video_vblank  = 1'b1;
assign audio_l       = 16'sd0;
assign audio_r       = 16'sd0;
assign hs_data_out   = 8'd0;
assign rr_req        = 2'd0;
assign rr_addr       = '0;
assign rr_ppu_req    = 2'd0;
assign rr_ppu_addr   = '0;
assign ddr_byte_en   = 1'b0;
assign ddr_byte_addr = 25'd0;

endmodule
