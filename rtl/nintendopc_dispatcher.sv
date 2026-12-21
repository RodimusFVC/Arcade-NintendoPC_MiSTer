//============================================================================
//  nintendopc_dispatcher - NintendoPC (PlayChoice-10) shared pools and board select
//  Copyright (C) 2026 Rodimus
//============================================================================

module nintendopc_dispatcher #(
    parameter int CFG_AT = 64
)
(
    input  logic        clk,
    input  logic        reset,
    input  logic        pause,
    input  logic  [7:0] variant,
    input  logic  [7:0] core_byte,
    input  logic  [7:0] game_flags2,
    input  logic  [1:0] bios_sel,       // Game Options "PC-10 BIOS": 0 Dual, 1 Single, 2 Singleb (change = reset)
    input  logic [59:0] slot_map,       // Players' Choice: cart number + 1 per slot (6 bits each, 0 = empty), from the top
    output logic        choice,         // the MRA is Players' Choice (game-ID mode 1)
    output logic        ce_pix,

    input  logic [47:0] in_ports,

    input  logic [24:0] ioctl_addr,
    input  logic  [7:0] ioctl_dout,
    input  logic        ioctl_wr0,
    input  logic        ioctl_wr1,

    output logic        ddr_row_req,
    output logic [24:0] ddr_row_addr,
    input  logic [63:0] ddr_row_q,
    input  logic        ddr_row_rdy,
    output logic        ddr_byte_en,
    output logic [24:0] ddr_byte_addr,
    input  logic  [7:0] ddr_byte_q,
    input  logic        ddr_byte_rdy,

    input  logic        crt_flip,
    input  logic  [8:0] gun_x,          // light-gun position in picture pixels (top level ctl_gun_cursor)
    input  logic  [8:0] gun_y,
    input  logic        xhair_en,
    // board NVRAM (flags2[4]: the E board): index-4 download / nvram.v save through port B of RAM block 6
    input  logic        nv_sel,
    input  logic [12:0] nv_addr,
    input  logic  [7:0] nv_din,
    input  logic        nv_we,
    output logic  [7:0] nv_q,
    input  logic        nv_clear,       // index-0 download: battery RAM starts at 0 (a set without a save file)
    input  logic  [3:0] h_adj,
    input  logic  [3:0] v_adj,

    output logic  [7:0] video_r,
    output logic  [7:0] video_g,
    output logic  [7:0] video_b,
    output logic        video_hs,
    output logic        video_vs,
    output logic        video_hblank,
    output logic        video_vblank,
    // menu screen (top monitor): its own dot clock and syncs, real time (not through raster_pace)
    output logic        menu_ce,
    output logic  [7:0] menu_r,
    output logic  [7:0] menu_g,
    output logic  [7:0] menu_b,
    output logic        menu_hs,
    output logic        menu_vs,
    output logic        menu_hblank,
    output logic        menu_vblank,
    output logic        single_out,     // Single / Singleb BIOS: one monitor
    output logic        game_mode,      // single monitor: 1 = game screen, 0 = menu
    output logic  [7:0] cart_type,      // the selected cart slot's cart (FF = empty): the top's light-gun controls

    output logic signed [15:0] audio_l,
    output logic signed [15:0] audio_r,

    input  logic [15:0] hs_address,
    input  logic  [7:0] hs_data_in,
    output logic  [7:0] hs_data_out,
    input  logic        hs_write
);

wire is_pc = variant == 8'd1;

/////////////////////////////  ROM layout (game-ID block core bytes)  /////////////////////////////
//   From CFG_AT (gen_mra table()): 4 common roles (base, length: 24-bit LE; absent = base FFFFFF), cart count, mode
//   (0: slot k = cart k; 1: Players' Choice), default slot map (10), then 20 bytes per cart: cart, flags (bit 0 WRAM),
//   PRG / CHR base + length, INST base, RP5H01 base. The catalogue (<= 64 carts) is in block RAM cat.

localparam int LAYOUT_BYTES = 36;
localparam int SLOT_BYTES = 20;

logic [LAYOUT_BYTES*8-1:0] rom_layout;
wire  [24:0] cfg_off = ioctl_addr - CFG_AT[24:0];

always_ff @(posedge clk) begin
    if (ioctl_wr1 && ioctl_addr >= CFG_AT[24:0] && cfg_off < LAYOUT_BYTES[24:0])
        rom_layout[cfg_off[5:0]*8 +: 8] <= ioctl_dout;
end
wire  [24:0] cat_off = cfg_off - 25'(LAYOUT_BYTES);
logic [10:0] cat_ra;
logic  [7:0] cat_q;
dpram_dc #(.widthad_a(11)) cat
(
    .clock_a(clk), .address_a(cat_off[10:0]), .data_a(ioctl_dout),
    .wren_a(ioctl_wr1 && ioctl_addr >= CFG_AT[24:0] && cfg_off >= 25'(LAYOUT_BYTES) && cat_off < 25'h800), .q_a(),
    .clock_b(clk), .address_b(cat_ra), .data_b(8'd0), .wren_b(1'b0), .q_b(cat_q)
);

function automatic logic [23:0] role_base(input logic [LAYOUT_BYTES*8-1:0] l, input int r); role_base = l[r*48 +: 24];      endfunction
function automatic logic [23:0] role_len (input logic [LAYOUT_BYTES*8-1:0] l, input int r); role_len  = l[r*48 + 24 +: 24]; endfunction
localparam int R_Z80 = 0, R_BCHR = 1, R_PROMS = 2, R_PAL = 3;     // gen_mra COMMON_ROLES
wire  [7:0] n_carts = rom_layout[24*8 +: 8];
wire        mode_ch = rom_layout[25*8];
assign choice = mode_ch;

// cart slot copy engine (below): the slot the BIOS selects is copied on chip; its fields go to the board
logic        cp_we_prg, cp_we_inst, cp_we_sec, cp_swap, cp_busy, cp_inst_busy;
logic [17:0] cp_wa;
logic  [7:0] cp_d;
logic  [3:0] pc_csel;
logic  [7:0] act_cart;
logic        act_wram, act_present;
logic [23:0] act_prg_len, act_chr_base, act_chr_len;

/////////////////////////////  Shared CPU / sound chip pool  /////////////////////////////

// t65 slot 0: the cart 2A03's 6502 core (through rp2a03 slot 0)
chip_pool_pkg::t65_i_t t65_0_i;
chip_pool_pkg::t65_o_t t65_0_o;

t65sv_t65 t65_0 (.clk(clk), .i(t65_0_i), .o(t65_0_o), .sync());

// rp2a03 slot 0 (APU + glue on t65 slot 0): the cart CPU
chip_pool_pkg::rp2a03_i_t rp2a03_0_i, rp_idle, pc_rp2a03_0_i;
chip_pool_pkg::rp2a03_o_t rp2a03_0_o;

assign rp_idle.reset   = 1'b1;
assign rp_idle.ce      = 1'b0;
assign rp_idle.nmi_n   = 1'b1;
assign rp_idle.ext_din = 8'hFF;
assign rp_idle.irq_n   = 1'b1;

assign rp2a03_0_i = is_pc ? pc_rp2a03_0_i : rp_idle;

logic [15:0] rp0_ext_a, rp0_aux_a, rp0_aux_b;
logic  [7:0] rp0_ext_dout;
logic        rp0_ext_rw;

// EXT_IRQ: the /IRQ pin (MMC3 on the G / H boards)
rp2a03 #(.PUT_INIT(1'b1), .FC_IRQ_EARLY(1'b1), .DMC_DMA_DOC(1'b1), .EXT_IRQ(1'b1)) rp2a03_0
(
    .clk(clk), .reset(rp2a03_0_i.reset), .ce(rp2a03_0_i.ce), .nmi_n(rp2a03_0_i.nmi_n),
    .t65_i(t65_0_i), .t65_o(t65_0_o),
    .ext_a(rp0_ext_a), .ext_rw(rp0_ext_rw), .ext_dout(rp0_ext_dout), .ext_din(rp2a03_0_i.ext_din),
    .aux_a(rp0_aux_a), .aux_b(rp0_aux_b), .irq_n(rp2a03_0_i.irq_n)
);
assign rp2a03_0_o.ext_a    = rp0_ext_a;
assign rp2a03_0_o.ext_rw   = rp0_ext_rw;
assign rp2a03_0_o.ext_dout = rp0_ext_dout;
assign rp2a03_0_o.aux_a    = rp0_aux_a;
assign rp2a03_0_o.aux_b    = rp0_aux_b;

// z80 slot 0 (reset_n on the bus: watchdog / BIOS reset): the BIOS Z80 (4 MHz)
chip_pool_pkg::z80r_i_t z80_0_i, z80_idle, pc_z80_0_i;
chip_pool_pkg::z80r_o_t z80_0_o;

assign z80_idle.reset_n = 1'b0;
assign z80_idle.ce      = 1'b0;
assign z80_idle.wait_n  = 1'b1;
assign z80_idle.int_n   = 1'b1;
assign z80_idle.nmi_n   = 1'b1;
assign z80_idle.di      = 8'hFF;

assign z80_0_i = is_pc ? pc_z80_0_i : z80_idle;

t80sv_z80r z80_0 (.clk(clk), .i(z80_0_i), .o(z80_0_o));

// PPU slot 0 (rp2c0xsv, MODEL_RT = 1: model per game, latched in reset): the game screen; palette PROM from the download
chip_pool_pkg::rp2c0x_i_t ppu_0_i, ppu_idle, pc_ppu_0_i, ppu_0_b;
chip_pool_pkg::rp2c0x_o_t ppu_0_o;

assign ppu_idle.rst_n  = 1'b0;
assign ppu_idle.por    = 1'b1;
assign ppu_idle.model  = 3'd1;
assign ppu_idle.ce_m   = 1'b0;
assign ppu_idle.cs     = 1'b0;
assign ppu_idle.a      = 3'd0;
assign ppu_idle.rw     = 1'b1;
assign ppu_idle.m2     = 1'b0;
assign ppu_idle.din    = 8'h00;
assign ppu_idle.vd_i   = 8'hFF;
assign ppu_idle.pal_we = 1'b0;
assign ppu_idle.pal_a  = 8'h00;
assign ppu_idle.pal_d  = 8'h00;

assign ppu_0_b = is_pc ? pc_ppu_0_i : ppu_idle;

wire [24:0] pal_off = ioctl_addr - 25'(role_base(rom_layout, R_PAL));
wire        pal_hit = ioctl_wr0 && role_base(rom_layout, R_PAL) != 24'hFFFFFF && pal_off < 25'(role_len(rom_layout, R_PAL));

always_comb begin
    ppu_0_i = ppu_0_b;
    ppu_0_i.pal_we = pal_hit;  ppu_0_i.pal_a = pal_off[7:0];  ppu_0_i.pal_d = ioctl_dout;
end

rp2c0xsv_fleet #(.MODEL_RT(1)) ppu_0 (.clk(clk), .i(ppu_0_i), .o(ppu_0_o));

// RP5H01 slot 0: the selected cart's chip; a slot swap re-inits it and loads its 16 PROM bytes
chip_pool_pkg::rp5h01_i_t rp5h01_0_i, rp5h01_0_b, pc_rp5h01_0_i;
chip_pool_pkg::rp5h01_o_t rp5h01_0_o;

assign rp5h01_0_b = pc_rp5h01_0_i;

always_comb begin
    rp5h01_0_i = rp5h01_0_b;
    rp5h01_0_i.por    = rp5h01_0_b.por || cp_swap;
    rp5h01_0_i.rom_we = cp_we_sec; rp5h01_0_i.rom_a = cp_wa[3:0]; rp5h01_0_i.rom_d = cp_d;
end

rp5h01_fleet rp5h01_0 (.clk(clk), .i(rp5h01_0_i), .o(rp5h01_0_o));

/////////////////////////////  Shared ROM blocks  /////////////////////////////
//   PRG store 256K (copy engine on port A, board reads on B); biosz 64K (BIOS code + INST ROM) and bchr 32K (menu
//   characters) from the download. DDR3 rows: rom_rows clients 0 copy engine, 1 spare, 2 CHR cache.

localparam int ROM_AW = 18;   // on-chip PRG store 256 KB

logic [ROM_AW-1:0] rom0_a, pc_rom0_a;
logic  [7:0] rom0_d;

assign rom0_a = is_pc ? pc_rom0_a : '0;

logic [15:0] biosz_a;
logic [14:0] bchr_a;
logic  [7:0] biosz_d, bchr_d;
// biosz: the download writes the BIOS variants (0x0000-0xBFFF); the copy engine writes the INST buffer (0xC000-0xDFFF)
dpram_dc #(.widthad_a(16)) biosz
(
    .clock_a(clk), .address_a(cp_we_inst ? {3'b110, cp_wa[12:0]} : ioctl_addr[15:0]), .data_a(cp_we_inst ? cp_d : ioctl_dout),
    .wren_a((ioctl_wr0 && ioctl_addr[24:16] == 9'h004 && ioctl_addr[15:14] != 2'b11) || cp_we_inst), .q_a(),
    .clock_b(clk), .address_b(biosz_a), .data_b(8'd0), .wren_b(1'b0), .q_b(biosz_d)
);
dpram_dc #(.widthad_a(15)) bchr
(
    .clock_a(clk), .address_a(ioctl_addr[14:0]), .data_a(ioctl_dout),
    .wren_a(ioctl_wr0 && ioctl_addr[24:15] == 10'h00A), .q_a(),
    .clock_b(clk), .address_b(bchr_a), .data_b(8'd0), .wren_b(1'b0), .q_b(bchr_d)
);

logic [2:0]       rr_req, rr_gnt, rr_rdy;
logic [2:0][24:0] rr_addr;
logic [63:0]      rr_q;
logic             cp_req, cc_req;
logic [24:0]      cp_addr, cc_addr;

assign rr_req  = {cc_req, 1'b0, cp_req};               // client 0 = slot copy engine, 1 spare, 2 = CHR cache
assign rr_addr = {cc_addr + 25'(act_chr_base), 25'd0, cp_addr};   // the cache works in cart-relative CHR offsets

rom_rows #(.N(3), .INFL(4)) rows
(
    .clk(clk), .reset(reset),
    .req(rr_req), .addr(rr_addr), .gnt(rr_gnt), .rdy(rr_rdy), .q(rr_q),
    .row_req(ddr_row_req), .row_addr(ddr_row_addr), .row_q(ddr_row_q), .row_rdy(ddr_row_rdy)
);

dpram_dc #(.widthad_a(ROM_AW)) rom
(
    .clock_a(clk), .address_a(cp_wa), .data_a(cp_d), .wren_a(cp_we_prg),
    .q_a(),
    .clock_b(clk), .address_b(rom0_a), .data_b(8'd0), .wren_b(1'b0),
    .q_b(rom0_d)
);

/////////////////////////////  Cart slot copy engine  /////////////////////////////
//   A CSEL change copies the selected cart from DDR3: INST ROM -> biosz 0xC000, 16 RP5H01 bytes, PRG -> the PRG store.
//   cp_busy holds the cart CPU, cp_inst_busy stalls Z80 INST / RP5H01 accesses. A new CSEL mid-copy drains and restarts.
// the cart in the selected slot: mode 0 = cart csel; Players' Choice = slot_map (cart + 1, 0 = empty)
wire  [5:0] map_k = pc_csel < 4'd10 ? slot_map[pc_csel * 6 +: 6] : 6'd0;
wire  [6:0] sel_cart = mode_ch ? {1'b0, map_k} - 7'd1 : {3'd0, pc_csel};
wire        sel_present = pc_csel < 4'd10 && (mode_ch ? map_k != 6'd0 : 1'b1) && {1'b0, sel_cart} < n_carts;
logic [8*SLOT_BYTES-1:0] sel_slot;                       // the cart's catalogue entry, read in CP_LOAD
logic  [4:0] ld_n;
logic [10:0] ld_base;
assign cat_ra = ld_base + {6'd0, ld_n};

typedef enum logic [1:0] {CP_IDLE, CP_DRAIN, CP_LOAD, CP_RUN} cp_state_t;
cp_state_t   cp_st = CP_IDLE;
logic  [4:0] cp_cs = 5'h1F;                             // slot latched (1F = none yet: the first slot after reset swaps)
logic  [1:0] cp_ph;                                     // 0 INST, 1 RP5H01, 2 PRG
logic [24:0] cp_ra, ph_src [3];                         // cp_ra: address of the request waiting for its grant
logic [18:0] cp_rq, cp_wr, ph_len [3];
logic  [2:0] cp_out;                                    // rows granted and not yet back
logic        cp_pend;                                   // a request waiting for its grant
logic [63:0] cp_fifo [4];
logic  [1:0] cp_fw, cp_fr;
logic  [2:0] cp_fn, cp_wb;
wire         cp_new = !reset && is_pc && cp_cs != {1'b0, pc_csel};
wire         cp_room = {1'b0, cp_out} + {1'b0, cp_fn} + {3'd0, cp_pend} < 4'd4;
wire         cp_pop = cp_st == CP_RUN && cp_fn != 3'd0 && cp_wb == 3'd7;
wire         cp_push = rr_rdy[0] && cp_st == CP_RUN;
wire  [63:0] cp_row = cp_fifo[cp_fr];
assign cp_busy      = cp_st != CP_IDLE || cp_new;
assign cp_inst_busy = cp_busy && (cp_st != CP_RUN || cp_ph != 2'd2);
assign cp_d         = cp_row[{cp_wb, 3'b000} +: 8];
assign cp_wa        = cp_wr[17:0];
wire         cp_wr_on = cp_st == CP_RUN && cp_fn != 3'd0;
assign cp_we_inst   = cp_wr_on && cp_ph == 2'd0;
assign cp_we_sec    = cp_wr_on && cp_ph == 2'd1;
assign cp_we_prg    = cp_wr_on && cp_ph == 2'd2;
assign cp_addr      = cp_ra;

always_ff @(posedge clk) begin
    cp_req  <= 1'b0;
    cp_swap <= 1'b0;
    if (reset || !is_pc) begin
        cp_st <= CP_IDLE; cp_cs <= 5'h1F; cp_out <= 3'd0; cp_pend <= 1'b0; cp_fn <= 3'd0; cp_fw <= 2'd0; cp_fr <= 2'd0;
        cp_wb <= 3'd0; act_present <= 1'b0; act_cart <= 8'hFF; act_wram <= 1'b0;
        act_prg_len <= 24'd0; act_chr_base <= 24'hFFFFFF; act_chr_len <= 24'd0;
    end else begin
        // rows in flight / waiting
        if (rr_gnt[0]) cp_pend <= 1'b0;
        cp_out <= cp_out + {2'd0, rr_gnt[0]} - {2'd0, rr_rdy[0]};
        if (cp_new && cp_st != CP_DRAIN) begin                         // a new slot: drop the copy in progress
            cp_st <= CP_DRAIN; cp_fn <= 3'd0; cp_fw <= 2'd0; cp_fr <= 2'd0; cp_wb <= 3'd0;
        end else case (cp_st)
            CP_DRAIN: if (cp_out == 3'd0 && !cp_pend && !rr_gnt[0] && !rr_rdy[0]) begin
                cp_cs   <= {1'b0, pc_csel};
                ld_base <= {sel_cart[5:0], 4'b0000} + {2'b00, sel_cart[5:0], 2'b00};   // cart x 20
                ld_n    <= 5'd0;
                if (sel_present) cp_st <= CP_LOAD;
                else begin
                    cp_swap <= 1'b1; act_present <= 1'b0; act_cart <= 8'hFF; act_wram <= 1'b0;
                    act_prg_len <= 24'd0; act_chr_base <= 24'hFFFFFF; act_chr_len <= 24'd0; cp_st <= CP_IDLE;
                end
            end
            CP_LOAD: begin                       // 20 catalogue bytes: byte n read at ld_n = n, shifted in at n + 1
                ld_n <= ld_n + 5'd1;
                if (ld_n != 5'd0 && ld_n <= 5'(SLOT_BYTES)) sel_slot <= {cat_q, sel_slot[8*SLOT_BYTES-1:8]};
                if (ld_n == 5'(SLOT_BYTES + 1)) begin
                cp_swap      <= 1'b1;
                act_present  <= sel_present;
                act_cart     <= sel_present ? sel_slot[7:0] : 8'hFF;
                act_wram     <= sel_present && sel_slot[8];
                act_prg_len  <= sel_present ? sel_slot[5*8 +: 24] : 24'd0;
                act_chr_base <= sel_present ? sel_slot[8*8 +: 24] : 24'hFFFFFF;
                act_chr_len  <= sel_present ? sel_slot[11*8 +: 24] : 24'd0;
                ph_src[0] <= 25'(sel_slot[14*8 +: 24]); ph_len[0] <= sel_slot[14*8 +: 24] == 24'hFFFFFF ? 19'd0 : 19'h2000;
                ph_src[1] <= 25'(sel_slot[17*8 +: 24]); ph_len[1] <= sel_slot[17*8 +: 24] == 24'hFFFFFF ? 19'd0 : 19'h10;
                ph_src[2] <= 25'(sel_slot[2*8 +: 24]);  ph_len[2] <= sel_slot[5*8 +: 24] > 24'h40000 ? 19'h40000 : sel_slot[5*8 +: 19];
                cp_ph <= 2'd0; cp_rq <= 19'd0; cp_wr <= 19'd0;
                cp_st <= CP_RUN;
                end
            end
            CP_RUN: begin
                // request the next row (its address stays in cp_ra until the grant)
                if (!cp_pend && cp_rq < ph_len[cp_ph] && cp_room) begin
                    cp_req <= 1'b1; cp_pend <= 1'b1; cp_ra <= ph_src[cp_ph] + {6'd0, cp_rq}; cp_rq <= cp_rq + 19'd8;
                end
                // rows back: into the FIFO; bytes out: one per clock
                if (cp_push) begin cp_fifo[cp_fw] <= rr_q; cp_fw <= cp_fw + 2'd1; end
                if (cp_wr_on) begin
                    cp_wr <= cp_wr + 19'd1;
                    cp_wb <= cp_wb + 3'd1;
                    if (cp_wb == 3'd7) cp_fr <= cp_fr + 2'd1;
                end
                cp_fn <= cp_fn + {2'd0, cp_push} - {2'd0, cp_pop};
                // phase done: every byte written, no row in flight
                if (cp_wr >= ph_len[cp_ph] && cp_out == 3'd0 && !cp_pend) begin
                    cp_rq <= 19'd0; cp_wr <= 19'd0;
                    if (cp_ph == 2'd2) cp_st <= CP_IDLE;
                    else cp_ph <= cp_ph + 2'd1;
                end
            end
            default: if (cp_new) cp_st <= CP_DRAIN;
        endcase
    end
end

`ifdef VERILATOR
always_ff @(posedge clk) if (cp_swap && act_present)
    $display("slot loaded: cart type %0d inst %h sec %h prg %h len %h chr %h", act_cart, ph_src[0], ph_src[1], ph_src[2], act_prg_len, act_chr_base);
`endif

/////////////////////////////  Shared RAM pool  /////////////////////////////
//   block  size  PlayChoice-10
//   0      2K    cart CPU work RAM $0000; B = hiscore
//   1      2K    Z80 RAM 8V
//   2      4K    nametables (2K CIRAM + 2K cart 4-screen)
//   3      8K    CHR RAM (B / D / H / I / K boards)
//   4      2K    Z80 RAM 8W
//   5      2K    BIOS video RAM 8R (A = Z80, B = menu video)
//   6      8K    cart WRAM $6000 (E board: NVRAM)
//   7      1K    menu colour PROMs (R 0-255, G 256-511, B 512-767): port A written from the download (role proms)
//   Private: none in boards. PPU OAM (256 B) / palette RAM (32 x 6) live inside the PPU chip model.
localparam int RAM_BLOCKS = 8;

ram_pool_pkg::pram_i_t [RAM_BLOCKS-1:0] pool_i, pc_pr_i;
ram_pool_pkg::pram_o_t [RAM_BLOCKS-1:0] pool_o;

ram_pool_pkg::pram_i_t [RAM_BLOCKS-1:0] pool_b;
assign pool_b = is_pc ? pc_pr_i : '0;

wire [24:0] prom_off = ioctl_addr - 25'(role_base(rom_layout, R_PROMS));
wire        prom_hit = ioctl_wr0 && role_base(rom_layout, R_PROMS) != 24'hFFFFFF && prom_off < 25'(role_len(rom_layout, R_PROMS))
                       && prom_off < 25'h400;

// NVRAM block 6: port B belongs to the NVRAM path while nv_sel (CPU paused / download in reset) or while clearing
logic [13:0] nv_clr = 14'h2000;                         // [13] = done
logic        nv_clear_q = 1'b0;
always_ff @(posedge clk) begin
    nv_clear_q <= nv_clear;
    if (nv_clear && !nv_clear_q) nv_clr <= 14'd0;
    else if (!nv_clr[13])        nv_clr <= nv_clr + 14'd1;
end
always_comb begin
    pool_i = pool_b;
    if (prom_hit) begin pool_i[7].a_addr = 16'(prom_off[9:0]); pool_i[7].a_d = ioctl_dout; pool_i[7].a_we = 1'b1; end
    if (!nv_clr[13]) begin
        pool_i[6].b_addr = 16'(nv_clr[12:0]); pool_i[6].b_d = 8'd0; pool_i[6].b_we = 1'b1;
    end else if (nv_sel) begin
        pool_i[6].b_addr = 16'(nv_addr); pool_i[6].b_d = nv_din; pool_i[6].b_we = nv_we;
    end
end
assign nv_q = pool_o[6].b_q;

function automatic int ram_aw(input int n);
    case (n)
        2:       ram_aw = 12;
        3, 6:    ram_aw = 13;
        7:       ram_aw = 10;
        default: ram_aw = 11;
    endcase
endfunction

genvar pn;
generate
    for (pn = 0; pn < RAM_BLOCKS; pn = pn + 1) begin : rpool
        localparam int AW = ram_aw(pn);
        dpram_dc #(.widthad_a(AW)) ram
        (
            .clock_a(clk), .address_a(pool_i[pn].a_addr[AW-1:0]), .data_a(pool_i[pn].a_d), .wren_a(pool_i[pn].a_we),
            .q_a(pool_o[pn].a_q),
            .clock_b(clk), .address_b(pool_i[pn].b_addr[AW-1:0]), .data_b(pool_i[pn].b_d), .wren_b(pool_i[pn].b_we),
            .q_b(pool_o[pn].b_q)
        );
    end
endgenerate

/////////////////////////////  CHR cache (PPU slot 0)  /////////////////////////////
//   PPU pattern rows on chip: demand fills from the look-ahead (chr_wait first) plus a background sweep. Data 16K, tags 2K.

localparam int CC_IW = 11;

ram_pool_pkg::pram_i_t [1:0] cc0_pr_i;
ram_pool_pkg::pram_o_t [1:0] cc0_pr_o;

genvar cn;
generate
    for (cn = 0; cn < 2; cn = cn + 1) begin : ccram
        localparam int AW = (cn == 0) ? CC_IW + 3 : CC_IW;
        dpram_dc #(.widthad_a(AW)) ram
        (
            .clock_a(clk), .address_a(cc0_pr_i[cn].a_addr[AW-1:0]), .data_a(cc0_pr_i[cn].a_d), .wren_a(cc0_pr_i[cn].a_we),
            .q_a(cc0_pr_o[cn].a_q),
            .clock_b(clk), .address_b(cc0_pr_i[cn].b_addr[AW-1:0]), .data_b(cc0_pr_i[cn].b_d), .wren_b(cc0_pr_i[cn].b_we),
            .q_b(cc0_pr_o[cn].b_q)
        );
    end
endgenerate

logic        pc_chr_en, pc_chr_need;
logic [24:0] pc_rd_ix, pc_la_ix, pc_sw_ix;
logic [12:0] cc0_sw_addr;
logic  [7:0] cc0_q;
logic        cc0_hit;

logic [9:0] cc0_sw_row;
assign cc0_sw_addr = {cc0_sw_row, 3'b000};             // sweep = the PPU's 1024 pattern rows (8K)
// a slot swap flushes the cache (its rows are the old cart's offsets): held in reset until every row it asked for has
// come back (a row arriving after the reset would be taken as a new request's)
logic [3:0] cc_out = 4'd0;
logic       cc_flush = 1'b0;
always_ff @(posedge clk) begin
    cc_out <= cc_out + {3'd0, cc_req} - {3'd0, rr_rdy[2]};
    if (cp_swap) cc_flush <= 1'b1;
    else if (cc_out == 4'd0 && !cc_req) cc_flush <= 1'b0;
end
ddr_row_cache #(.IW(CC_IW), .RB(18), .SWB(10)) cc_0
(
    .clk(clk), .reset(reset || cc_flush), .en(is_pc && pc_chr_en),
    .ann_valid(ppu_0_o.la_valid && !ppu_0_o.la_addr[13]), .ann_ix(pc_la_ix), .rd_ix(pc_rd_ix),
    .rd_need(is_pc && pc_chr_need),
    .sw_row(cc0_sw_row), .sw_ix(pc_sw_ix), .rd_q(cc0_q), .rd_hit(cc0_hit),
    .rr_req(cc_req), .rr_addr(cc_addr), .rr_gnt(rr_gnt[2]), .rr_rdy(rr_rdy[2]), .rr_q(rr_q),
    .pr_i(cc0_pr_i), .pr_o(cc0_pr_o)
);

/////////////////////////////  Boards  /////////////////////////////

// variant 1: PlayChoice-10; others: no board (black, silent). The board runs in board time (ce_m stalls on CHR misses,
// up to 2x real time); raster_pace re-times the game screen to the real dot clock (CLK_SYS / 8).
logic        pc_ce, pc_hs, pc_vs, pc_hb, pc_vb;
logic  [7:0] pc_r, pc_g, pc_b, pc_hs_d;
logic signed [15:0] pc_audio_l, pc_audio_r;
logic        pc_bce, pc_bhs, pc_bvs, pc_bhb, pc_bvb;           // board side (board time)
logic  [7:0] pc_br, pc_bg, pc_bb;
logic signed [15:0] pc_baudio_l, pc_baudio_r;
logic        pc_mce, pc_mhs, pc_mvs, pc_mhb, pc_mvb, pc_single, pc_gmode;    // menu screen (real time)
logic  [7:0] pc_mr, pc_mg, pc_mb;

logic       pace_run, pace_don;
logic [2:0] dot_div = 3'd0;
always_ff @(posedge clk) dot_div <= dot_div + 3'd1;
wire        dot_ce = dot_div == 3'd7;
logic [59:0] pace_dot;
logic [15:0] pace_underflows;
localparam int PACE_AW = 11;                       // 2048 dots
logic [PACE_AW:0] pace_level;
raster_pace #(.DW(60), .AW(PACE_AW), .HIGH((1 << PACE_AW) - 192), .START(1 << (PACE_AW - 1))) pace
(
    .clk(clk), .reset(reset | ~is_pc), .b_ce(pc_bce),
    .b_d({pc_br, pc_bg, pc_bb, pc_bhs, pc_bvs, pc_bhb, pc_bvb, pc_baudio_l, pc_baudio_r}),
    .run(pace_run), .d_ce(dot_ce), .d_q(pace_dot), .d_on(pace_don), .underflows(pace_underflows), .level(pace_level)
);
assign pc_ce                = dot_ce;
assign {pc_r, pc_g, pc_b}   = pace_dot[59:36];
assign {pc_hs, pc_vs}       = pace_don ? pace_dot[35:34] : 2'b00;
assign {pc_hb, pc_vb}       = pace_don ? pace_dot[33:32] : 2'b11;
assign pc_audio_l           = pace_dot[31:16];
assign pc_audio_r           = pace_dot[15:0];
`ifdef VERILATOR
// FIFO health every 300 display frames: underflows = the board fell behind real time (a visible hiccup)
integer pd_fr = 0, pd_min = 1 << 20;
logic   pd_vb = 1'b1;
always_ff @(posedge clk) if (pace_don && dot_ce && pd_fr >= 10 && int'(pace_level) < pd_min) pd_min <= int'(pace_level);
always_ff @(posedge clk) if (dot_ce && pace_don) begin
    pd_vb <= pace_dot[32];
    if (pace_dot[32] && !pd_vb) begin
        pd_fr <= pd_fr + 1;
        if (pd_fr % 300 == 299) $display("display frame %0d: raster_pace underflows %0d, lowest level %0d of %0d (deepest dip %0d dots)", pd_fr + 1, pace_underflows, pd_min, (1 << PACE_AW) - 192, (1 << PACE_AW) - 192 - pd_min);
    end
end
`endif

assign pc_hs_d          = 8'd0;

pc10_board pc10
(
    .clk(clk),
    .reset(reset | ~is_pc),
    .pause(pause),
    .adv(pace_run),
    .core_byte(core_byte),
    .game_flags2(game_flags2),
    .bios_sel(bios_sel),
    .in_ports(in_ports),
    .bios_base(role_base(rom_layout, R_Z80)),
    .bchr_base(role_base(rom_layout, R_BCHR)),
    .csel(pc_csel),
    .cart_type(act_cart),
    .cart_wram(act_wram),
    .cart_present(act_present),
    .prg_len(act_prg_len),
    .chr_len(act_chr_len),
    .cart_swap(cp_swap),
    .cart_busy(cp_busy),
    .inst_busy(cp_inst_busy),
    .rom0_a(pc_rom0_a),
    .rom0_d(rom0_d),
    .rp2a03_0_i(pc_rp2a03_0_i),
    .rp2a03_0_o(rp2a03_0_o),
    .z80_0_i(pc_z80_0_i),
    .z80_0_o(z80_0_o),
    .ppu_0_i(pc_ppu_0_i),
    .ppu_0_o(ppu_0_o),
    .rp5h01_0_i(pc_rp5h01_0_i),
    .rp5h01_0_o(rp5h01_0_o),
    .pr_i(pc_pr_i),
    .pr_o(pool_o),
    .biosz_a(biosz_a),
    .biosz_d(biosz_d),
    .bchr_a(bchr_a),
    .bchr_d(bchr_d),
    .chr_en(pc_chr_en),
    .chr_rd_ix(pc_rd_ix),
    .chr_la_ix(pc_la_ix),
    .chr_sw_addr(cc0_sw_addr),
    .chr_sw_ix(pc_sw_ix),
    .chr_q(cc0_q),
    .chr_hit(cc0_hit),
    .chr_need(pc_chr_need),
    .gun_x(gun_x),
    .gun_y(gun_y),
    .xhair_en(xhair_en),
    .crt_flip(crt_flip),
    .ce_pix(pc_bce),
    .video_r(pc_br),
    .video_g(pc_bg),
    .video_b(pc_bb),
    .video_hs(pc_bhs),
    .video_vs(pc_bvs),
    .video_hblank(pc_bhb),
    .video_vblank(pc_bvb),
    .audio_l(pc_baudio_l),
    .audio_r(pc_baudio_r),
    .menu_ce(pc_mce),
    .menu_r(pc_mr),
    .menu_g(pc_mg),
    .menu_b(pc_mb),
    .menu_hs(pc_mhs),
    .menu_vs(pc_mvs),
    .menu_hblank(pc_mhb),
    .menu_vblank(pc_mvb),
    .single_out(pc_single),
    .game_mode(pc_gmode)
);

assign ce_pix       = is_pc ? pc_ce : 1'b0;
assign video_r      = is_pc ? pc_r  : 8'd0;
assign video_g      = is_pc ? pc_g  : 8'd0;
assign video_b      = is_pc ? pc_b  : 8'd0;
assign video_hs     = is_pc ? pc_hs : 1'b0;
assign video_vs     = is_pc ? pc_vs : 1'b0;
assign video_hblank = is_pc ? pc_hb : 1'b1;
assign video_vblank = is_pc ? pc_vb : 1'b1;
assign menu_ce      = pc_mce;
assign menu_r       = is_pc ? pc_mr : 8'd0;
assign menu_g       = is_pc ? pc_mg : 8'd0;
assign menu_b       = is_pc ? pc_mb : 8'd0;
assign menu_hs      = pc_mhs;
assign menu_vs      = pc_mvs;
assign menu_hblank  = pc_mhb;
assign menu_vblank  = pc_mvb;
assign single_out   = is_pc && pc_single;
assign game_mode    = is_pc && pc_gmode;
assign cart_type    = act_cart;
assign audio_l      = is_pc ? pc_audio_l : 16'sd0;
assign audio_r      = is_pc ? pc_audio_r : 16'sd0;
assign hs_data_out  = is_pc ? pc_hs_d : 8'd0;
assign ddr_byte_en   = 1'b0;
assign ddr_byte_addr = 25'd0;

endmodule
