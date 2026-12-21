//============================================================================
//  pc10_board.sv - Nintendo PlayChoice-10 (PCH1-CPU + cart slots)
//  Copyright (C) 2026 Rodimus
//  Based on MAME playch10.cpp (Nicola Salmoria, Ernesto Corvi, Brad Oliver, BSD-3-Clause)
//
//  Two time bases: cart side (2A03, PPU, mappers, sound) in board time (ce_m = adv && !chr_wait); BIOS side (Z80,
//  outlatches, menu screen) in real time. They meet only through the outlatches and INT DETECT.
//  bios_sel (latched in reset): 0 Dual / 1 Single / 2 Singleb; Single shows menu or game, toggled by DISP MASK 0 -> 1.
//  Z80: $0000 BIOS 16K, $8000 RAM 8V, $8800 8W, $9000 video RAM 8R, $C000 cart INST 8K, $E000 RP5H01 port.
//  I/O: IN 0 keys + INT DETECT, IN 1 / 2 DIPs, IN 3 DETECT CLR; OUT 00-07 / 08-0F = LS259 7D / 7E.
//  Cart types: 0 std V, 1 std H, 2 gun, 3 A, 4 B, 5 C, 6 D, 7 E, 8 F, 9 G, 10 G 4-screen, 11 H, 12 I, 13 K.
//============================================================================
module pc10_board
(
    input  logic        clk,            // CLK_SYS = 42.954545 MHz = 2 x the 21.47727 MHz cart crystal
    input  logic        reset,
    input  logic        pause,
    input  logic        adv,            // the cart side may advance this clk (raster_pace: board time, up to 2x real time)
    input  logic  [7:0] core_byte,
    input  logic  [7:0] game_flags2,
    input  logic  [1:0] bios_sel,
    input  logic [47:0] in_ports,       // BIOS, P1, P2, SW1, SW2, TRIGGER (gen_mra PORTS)
    input  logic [23:0] bios_base,      // index-0 address of the BIOS code (role z80, biosz) / menu characters (bchr)
    input  logic [23:0] bchr_base,
    output logic  [3:0] csel,           // selected cart slot
    input  logic  [7:0] cart_type,      // the selected slot's cart (copied on chip), FF = empty
    input  logic        cart_wram,
    input  logic        cart_present,
    input  logic [23:0] prg_len,
    input  logic [23:0] chr_len,
    input  logic        cart_swap,      // pulse: a new slot was latched (cart chips reset)
    input  logic        cart_busy,      // its PRG is being copied: the cart CPU holds
    input  logic        inst_busy,      // its INST ROM / RP5H01 bytes are being copied: Z80 accesses to them wait
    output logic [17:0] rom0_a,         // PRG store: the selected cart's PRG from 0
    input  logic  [7:0] rom0_d,
    output chip_pool_pkg::rp2a03_i_t  rp2a03_0_i,
    input  chip_pool_pkg::rp2a03_o_t  rp2a03_0_o,
    output chip_pool_pkg::z80r_i_t    z80_0_i,
    input  chip_pool_pkg::z80r_o_t    z80_0_o,
    output chip_pool_pkg::rp2c0x_i_t  ppu_0_i,
    input  chip_pool_pkg::rp2c0x_o_t  ppu_0_o,
    output chip_pool_pkg::rp5h01_i_t  rp5h01_0_i,
    input  chip_pool_pkg::rp5h01_o_t  rp5h01_0_o,
    output ram_pool_pkg::pram_i_t [7:0] pr_i,
    input  ram_pool_pkg::pram_o_t [7:0] pr_o,
    output logic [15:0] biosz_a,        // on-chip store biosz: BIOS Z80 code (3 variants), INST buffer at 0xC000
    input  logic  [7:0] biosz_d,
    output logic [14:0] bchr_a,         // on-chip store bchr: menu characters
    input  logic  [7:0] bchr_d,
    // CHR ROM through the dispatcher's ddr_row_cache on PPU slot 0: the board maps PPU pattern addresses to index-0 bytes
    output logic        chr_en,
    output logic [24:0] chr_rd_ix,
    output logic [24:0] chr_la_ix,
    input  logic [12:0] chr_sw_addr,
    output logic [24:0] chr_sw_ix,
    input  logic  [7:0] chr_q,
    input  logic        chr_hit,
    output logic        chr_need,           // the board waits on chr_rd_ix: the cache fetches that row first
    input  logic  [8:0] gun_x,
    input  logic  [8:0] gun_y,
    input  logic        xhair_en,
    input  logic        crt_flip,           // the menu screen flips itself; the game screen is flipped by the frame store
    // game screen (bottom monitor): board time, into the dispatcher's raster_pace
    output logic        ce_pix,
    output logic  [7:0] video_r,
    output logic  [7:0] video_g,
    output logic  [7:0] video_b,
    output logic        video_hs,
    output logic        video_vs,
    output logic        video_hblank,
    output logic        video_vblank,
    output logic signed [15:0] audio_l,
    output logic signed [15:0] audio_r,
    // menu screen (top monitor): real time, its own dot clock
    output logic        menu_ce,
    output logic  [7:0] menu_r,
    output logic  [7:0] menu_g,
    output logic  [7:0] menu_b,
    output logic        menu_hs,
    output logic        menu_vs,
    output logic        menu_hblank,
    output logic        menu_vblank,
    output logic        single_out,         // Single / Singleb BIOS: one monitor
    output logic        game_mode           // single monitor: 1 = the game screen is shown, 0 = the menu
);

wire [3:0] cart  = cart_type[3:0];
wire       wram6 = cart_wram;
wire       unused_cfg = |{core_byte, game_flags2};      // per slot now (cart_type / cart_wram)

// BIOS variant i at i x 0x4000 inside role z80 (gen_mra PC10_BIOS stride); the menu characters are one copy.
wire [23:0] z80_base = bios_base;
wire [23:0] bch_base = bchr_base;
wire  [7:0] prg_chunks = prg_len[20:13];
wire  [7:0] prg_mask   = prg_chunks - 8'd1;
wire  [7:0] chr_mask   = chr_len[17:10] - 8'd1;         // 1K units (no CHR ROM: unused)

logic [1:0] bsel = 2'd0;
always_ff @(posedge clk) if (reset) bsel <= (bios_sel == 2'd3) ? 2'd0 : bios_sel;
wire single = bsel != 2'd0;

//----------------------------------------------------------------------------------------------- BIOS clocks (real time)
// CLK_SYS = 472.5 / 11 MHz: Z80 8 MHz / 2 = 88 / 945 of CLK_SYS, menu dot 20.160 MHz / 4 = 88 / 750 #unverified (the
// 6M LS161 ratio is not traced)
logic [0:0] ce_z_v, ce_t_v;
frac_cen #(.W(1)) u_ce_z (.clk(clk), .n(10'd88), .m(10'd945), .cen(ce_z_v));
frac_cen #(.W(1)) u_ce_t (.clk(clk), .n(10'd88), .m(10'd750), .cen(ce_t_v));
wire ce_z = ce_z_v[0];
wire ce_t = ce_t_v[0];

//----------------------------------------------------------------------------------------------- BIOS outlatches (LS259 7D / 7E)
logic [7:0] q1, q2;                                     // power-on: all low
wire  sdcs      = !q1[0];                               // menu video off + video RAM writable
wire  cntrl_msk = !q1[1];
wire  dispmask  = !q1[2];
wire  snd_on    =  q1[3];                               // muted while Q3 = 0
wire  game_res  = !q1[4];                               // cart CPU /RESET
wire  game_stop = !q1[5];                               // cart CPU halted: its cycle counter holds #unverified
wire  nmi_en    =  q2[0];
wire  dog_di    =  q2[1];
wire  up8w      =  q2[7];
assign csel = q2[6:3];

//----------------------------------------------------------------------------------------------- cart clocks / bus glue (board time)
// master tick = one 21.47727 MHz tick (ce_m): 12 per CPU cycle, ce_cpu at tick 11, m2 on ticks 6-11. Pause / GAMESTOP
// hold the CPU at a cycle boundary (m2 low); the PPU runs on.
logic       chr_wait;
wire        ce_m = adv && !chr_wait;
assign chr_need = chr_wait;
wire        cart_rst = reset || game_res;
wire        hold = pause || game_stop || cart_busy;
wire        map_rst = reset || cart_swap;                // cart chips (mappers) reset with the board or a new slot
logic [3:0] mc = 4'd4, rc = 4'd0;
always_ff @(posedge clk) begin
    if (cart_rst) begin
        mc <= 4'd4;
        if (ce_m) rc <= (rc == 4'd11) ? 4'd0 : rc + 4'd1;
    end else if (ce_m && !(hold && mc == 4'd0))
        mc <= (mc == 4'd11) ? 4'd0 : mc + 4'd1;
end
wire run    = !(hold && mc == 4'd0);
wire ce_cpu = ce_m && (cart_rst ? rc == 4'd11 : (mc == 4'd11 && run));
wire m2     = !cart_rst && mc >= 4'd6;
logic m2_q = 1'b0;
always_ff @(posedge clk) m2_q <= m2;
wire m2_fall = m2_q && !m2;
logic rd_n_q = 1'b1;
always_ff @(posedge clk) rd_n_q <= ppu_0_o.rd_n;
wire  ppu_rd_end = !rd_n_q && ppu_0_o.rd_n;             // end of a PPU-bus read (MMC2 latch point)

wire [15:0] a  = rp2a03_0_o.ext_a;
wire        rw = rp2a03_0_o.ext_rw;
wire  [7:0] wd = rp2a03_0_o.ext_dout;
wire        wr_cyc = ce_cpu && !rw;
wire        rd_cyc = ce_cpu &&  rw;

//----------------------------------------------------------------------------------------------- PPU
// PPU RES (7E Q2): the PPU is reset when the latch output goes high; held for 63 master ticks
logic       ppu_res = 1'b0;
logic [5:0] ppu_res_n = 6'd0;
wire ppu_cs = a[15:13] == 3'b001;
logic [7:0] ppu_dq = 8'h00;
always_ff @(posedge clk) if (m2) ppu_dq <= ppu_0_o.dout;
assign ppu_0_i.rst_n  = !(reset || ppu_res);
assign ppu_0_i.por    = reset;
assign ppu_0_i.model  = 3'd1;                           // RP2C03B
assign ppu_0_i.ce_m   = ce_m;
assign ppu_0_i.cs     = ppu_cs;
assign ppu_0_i.a      = a[2:0];
assign ppu_0_i.rw     = rw;
assign ppu_0_i.m2     = m2;
assign ppu_0_i.din    = wd;
assign ppu_0_i.pal_we = 1'b0;                           // palette ROM: loaded by the dispatcher from the download
assign ppu_0_i.pal_a  = 8'h00;
assign ppu_0_i.pal_d  = 8'h00;

//----------------------------------------------------------------------------------------------- light gun (zapper)
// Photodiode: light when the r + g + b of the 81 pixels within radius 5 of the gun, drawn in the last 22 lines, reach
// 0xC0 x 81. Coordinates = the output picture's (where the crosshair is drawn).
wire        is_gun = cart == 4'd2;
logic [8:0] crop_x = 9'd0, crop_y = 9'd0, vline = 9'd0;
logic       crop_hb = 1'b1, crop_vb = 1'b1, vfirst = 1'b0;
wire  [8:0] pic_x = crop_x - 9'd17;                     // picture x of the pixel on the outputs now
wire        pic_on = !ppu_0_o.hblank && !ppu_0_o.vblank && crop_x >= 9'd17 && crop_x < 9'd273 && crop_y < 9'd240;
logic [8:0] gx = 9'd128, gy = 9'd120;                   // gun position, taken at the frame start
logic [10*14+13:0] rsum;                                // r + g + b per circle row (row r = line gy - 5 + r)
wire  signed [9:0] dxs = $signed({1'b0, pic_x}) - $signed({1'b0, gx});
wire  signed [9:0] dys = $signed({1'b0, crop_y}) - $signed({1'b0, gy});
wire  [9:0] adx = dxs[9] ? -dxs : dxs;
wire  [9:0] ady = dys[9] ? -dys : dys;
// half-chord of the radius-5 circle per row distance: x^2 + y^2 <= 25
wire  [9:0] chord = ady == 10'd0 ? 10'd5 : ady <= 10'd3 ? 10'd4 : ady == 10'd4 ? 10'd3 : ady == 10'd5 ? 10'd0 : 10'd1023;
wire        in_circle = ady <= 10'd5 && adx <= chord;
wire  [3:0] crow = 4'(dys + 10'sd5);
always_ff @(posedge clk) begin
    if (ppu_0_o.pix_ce) begin
        crop_x  <= ppu_0_o.hblank ? 9'd0 : crop_x + 9'd1;
        crop_hb <= ppu_0_o.hblank;
        crop_vb <= ppu_0_o.vblank;
        if (ppu_0_o.vblank) crop_y <= 9'd0;
        else if (ppu_0_o.hblank && !crop_hb) crop_y <= crop_y + 9'd1;
        // the beam's line advances at picture x 0 (as the screen's vpos): line 0 = the first picture line
        if (!ppu_0_o.vblank && crop_vb) begin vfirst <= 1'b1; gx <= gun_x; gy <= gun_y; rsum <= '0; end
        if (!ppu_0_o.hblank && crop_x == 9'd17) begin vline <= vfirst ? 9'd0 : vline + 9'd1; vfirst <= 1'b0; end
        if (pic_on && in_circle)
            rsum[crow*14 +: 14] <= rsum[crow*14 +: 14] + 14'(ppu_0_o.r8) + 14'(ppu_0_o.g8) + 14'(ppu_0_o.b8);
    end
end
// rows inside the sustain window: line gy - 5 + r with vline - 22 < line <= vline (drawn this frame)
logic [17:0] lsum;
integer gr;
always_comb begin
    lsum = 18'd0;
    for (gr = 0; gr < 11; gr = gr + 1)
        if ({1'b0, gy} + 10'(gr) >= 10'd5 && {1'b0, gy} + 10'(gr) - 10'd5 <= {1'b0, vline} &&
            {1'b0, gy} + 10'(gr) - 10'd5 + 10'd22 > {1'b0, vline})
            lsum = lsum + 18'(rsum[gr*14 +: 14]);
end
wire light = is_gun && lsum >= 18'd15552;               // 0xC0 x 81

//----------------------------------------------------------------------------------------------- cart inputs ($4016 / $4017)
// A $4016 write with D0 low loads both pad latches; CNTRL MASK drops P1 Select / Start. Reads shift; bit 6 = open bus.
// $4017 (gun sets): bit 3 = no light, bit 4 = trigger (port bit, idle high) unless CNTRL MASK.
wire [7:0] p1 = in_ports[15:8], p2 = in_ports[23:16], trig = in_ports[47:40];
logic [7:0] lat0, lat1;
wire  [7:0] r4016 = {1'b0, 1'b1, 5'd0, lat0[0]};
wire  [7:0] r4017 = {1'b0, 1'b1, 1'b0, is_gun && !cntrl_msk && trig[0], is_gun && !light, 2'd0, lat1[0]};

//----------------------------------------------------------------------------------------------- cart mappers
logic [2:0] mir_rst;
always_comb
    case (cart)
        4'd1:    mir_rst = 3'd1;                        // horizontal
        4'd10:   mir_rst = 3'd4;                        // G type 2: four-screen
        4'd12:   mir_rst = 3'd2;                        // I: one-screen low
        default: mir_rst = 3'd0;                        // vertical
    endcase
wire is_mmc1 = cart == 4'd6 || cart == 4'd8 || cart == 4'd13;
wire is_mmc3 = cart == 4'd9 || cart == 4'd10 || cart == 4'd11;
wire chr_ram_all = cart == 4'd4 || cart == 4'd6 || cart == 4'd12 || cart == 4'd13;

logic [2:0] mir_q;                                      // 0 V, 1 H, 2 one-screen low, 3 one-screen high, 4 four-screen
logic [1:0] chr8;                                       // A / C: 8K CHR bank
logic [7:0] prg_r;                                      // B: 16K bank, I: 32K bank
logic [4:0] m1_sr, m1_ctrl, m1_chr0, m1_chr1, m1_prg; logic [2:0] m1_n;
logic [3:0] e_prg; logic [4:0] e_b0, e_b1, e_b2, e_b3; logic e_l0, e_l1;   // e_lN = 1: latch FD
logic [7:0] g_cmd, g_r0, g_r1, g_r2, g_r3, g_r4, g_r5, g_r6, g_r7;
logic [7:0] irq_lat, irq_cnt; logic irq_en, irq_q; logic [1:0] a12_low;

// combinational bank map: pw = 8K PRG chunk per CPU window, cw = 1K CHR unit per PPU window, cr = window is CHR RAM
logic [7:0] pw0, pw1, pw2, pw3;
logic [7:0] cw [8];
logic [7:0] cr;
logic [2:0] mir;
logic [3:0] lo16, hi16;
logic [4:0] c4lo, c4hi;
wire  [7:0] last  = prg_chunks - 8'd1;
integer k;
always_comb begin
    pw0 = prg_chunks - 8'd4; pw1 = prg_chunks - 8'd3; pw2 = prg_chunks - 8'd2; pw3 = last;
    for (k = 0; k < 8; k = k + 1) cw[k] = 8'(k);
    cr  = chr_ram_all ? 8'hFF : 8'h00;
    mir = mir_q;
    lo16 = 4'd0; hi16 = 4'd0; c4lo = 5'd0; c4hi = 5'd0;
    case (cart)
        4'd3, 4'd5: for (k = 0; k < 8; k = k + 1) cw[k] = {3'd0, chr8, 3'(k)};               // A / C
        4'd4: begin pw0 = {prg_r[6:0], 1'b0}; pw1 = {prg_r[6:0], 1'b1}; end                   // B (UNROM)
        4'd12: begin pw0 = {prg_r[5:0], 2'd0}; pw1 = {prg_r[5:0], 2'd1};                      // I (AOROM)
                     pw2 = {prg_r[5:0], 2'd2}; pw3 = {prg_r[5:0], 2'd3}; end
        4'd7: begin                                                                         // E (MMC2)
            pw0 = {4'd0, e_prg};
            for (k = 0; k < 4; k = k + 1) begin
                cw[k]     = {1'b0, e_l0 ? e_b0 : e_b1, 2'(k)};
                cw[4 + k] = {1'b0, e_l1 ? e_b2 : e_b3, 2'(k)};
            end
        end
        default: begin
            if (is_mmc1) begin
                // ctrl[3:2]: 0 / 1 32K, 2 fixed first + switch $C000, 3 switch $8000 + fixed last; ctrl[4] CHR 4K
                if (!m1_ctrl[3])      begin lo16 = {m1_prg[3:1], 1'b0}; hi16 = {m1_prg[3:1], 1'b1}; end
                else if (!m1_ctrl[2]) begin lo16 = 4'd0;                hi16 = m1_prg[3:0]; end
                else                  begin lo16 = m1_prg[3:0];         hi16 = 4'(last[7:1]); end
                pw0 = {3'd0, lo16, 1'b0}; pw1 = {3'd0, lo16, 1'b1}; pw2 = {3'd0, hi16, 1'b0}; pw3 = {3'd0, hi16, 1'b1};
                c4lo = m1_ctrl[4] ? m1_chr0 : {m1_chr0[4:1], 1'b0};
                c4hi = m1_ctrl[4] ? m1_chr1 : {m1_chr0[4:1], 1'b1};
                for (k = 0; k < 4; k = k + 1) begin
                    cw[k]     = {1'b0, c4lo, 2'(k)};
                    cw[4 + k] = {1'b0, c4hi, 2'(k)};
                end
                case (m1_ctrl[1:0]) 2'd0: mir = 3'd2; 2'd1: mir = 3'd3; 2'd2: mir = 3'd0; default: mir = 3'd1; endcase
            end
            if (is_mmc3) begin
                // cmd[6]: $8000 / $C000 swap of R6 and the fixed second-last bank; cmd[7]: CHR A12 inversion
                pw0 = g_cmd[6] ? prg_chunks - 8'd2 : g_r6;
                pw1 = g_r7;
                pw2 = g_cmd[6] ? g_r6 : prg_chunks - 8'd2;
                cw[{g_cmd[7], 2'd0}] = {g_r0[7:1], 1'b0}; cw[{g_cmd[7], 2'd1}] = {g_r0[7:1], 1'b1};
                cw[{g_cmd[7], 2'd2}] = {g_r1[7:1], 1'b0}; cw[{g_cmd[7], 2'd3}] = {g_r1[7:1], 1'b1};
                cw[{!g_cmd[7], 2'd0}] = g_r2; cw[{!g_cmd[7], 2'd1}] = g_r3;
                cw[{!g_cmd[7], 2'd2}] = g_r4; cw[{!g_cmd[7], 2'd3}] = g_r5;
                if (cart == 4'd11) for (k = 0; k < 8; k = k + 1) cr[k] = cw[k][6];           // H: bit 6 = CHR RAM
            end
        end
    endcase
end

// mapper registers, written from the cart CPU. Board reset or a new slot: GAMERES resets the cart CPU, not the mapper.
always_ff @(posedge clk) begin
    if (map_rst) begin
        mir_q <= mir_rst; chr8 <= 2'd0; prg_r <= 8'd0;
        m1_sr <= 5'd0; m1_n <= 3'd0; m1_ctrl <= 5'h0C; m1_chr0 <= 5'd0; m1_chr1 <= 5'd0; m1_prg <= 5'd0;
        e_prg <= 4'd0; e_b0 <= 5'd0; e_b1 <= 5'd0; e_b2 <= 5'd0; e_b3 <= 5'd0; e_l0 <= 1'b0; e_l1 <= 1'b0;
        g_cmd <= 8'd0; g_r0 <= 8'd0; g_r1 <= 8'd2; g_r2 <= 8'd4; g_r3 <= 8'd5; g_r4 <= 8'd6; g_r5 <= 8'd7;
        g_r6 <= 8'h1E; g_r7 <= 8'h1F;
        irq_lat <= 8'd0; irq_cnt <= 8'd0; irq_en <= 1'b0; irq_q <= 1'b0; a12_low <= 2'd0;
        lat0 <= 8'd0; lat1 <= 8'd0;
    end else begin
        // ---- $4016: a write with D0 low loads both pads; CNTRL MASK drops P1 Select / Start
        if (wr_cyc && a == 16'h4016 && !wd[0]) begin lat0 <= cntrl_msk ? (p1 & 8'hF3) : p1; lat1 <= p2; end
        if (rd_cyc && a == 16'h4016) lat0 <= {1'b0, lat0[7:1]};
        if (rd_cyc && a == 16'h4017) lat1 <= {1'b0, lat1[7:1]};
        // ---- C: $6000 write = CHR 8K bank (bit 1)
        if (cart == 4'd5 && wr_cyc && a == 16'h6000) chr8 <= {1'b0, wd[1]};
        if (wr_cyc && a[15]) begin
            case (cart)
                4'd3: if (a[14:12] == 3'd0) chr8 <= wd[1:0];                                // A: $8000-$8FFF
                4'd4: prg_r <= wd;                                                          // B
                4'd12: begin prg_r <= wd; mir_q <= wd[4] ? 3'd3 : 3'd2; end                // I
                4'd7: case (a[14:12])                                                       // E (MMC2)
                          3'd2: e_prg <= wd[3:0];
                          3'd3: e_b0 <= wd[4:0];
                          3'd4: e_b1 <= wd[4:0];
                          3'd5: e_b2 <= wd[4:0];
                          3'd6: e_b3 <= wd[4:0];
                          3'd7: mir_q <= wd[0] ? 3'd1 : 3'd0;
                          default: ;
                      endcase
                default: begin
                    if (is_mmc1) begin                                                      // D / F / K (MMC1)
                        if (wd[7]) begin m1_n <= 3'd0; m1_ctrl <= m1_ctrl | 5'h0C; end
                        else begin
                            m1_sr <= {wd[0], m1_sr[4:1]};
                            m1_n  <= (m1_n == 3'd4) ? 3'd0 : m1_n + 3'd1;
                            if (m1_n == 3'd4)
                                case (a[14:13])
                                    2'd0: m1_ctrl <= {wd[0], m1_sr[4:1]};
                                    2'd1: m1_chr0 <= {wd[0], m1_sr[4:1]};
                                    2'd2: m1_chr1 <= {wd[0], m1_sr[4:1]};
                                    default: m1_prg <= {wd[0], m1_sr[4:1]};
                                endcase
                        end
                    end
                    if (is_mmc3)                                                            // G / H (MMC3)
                        case ({a[14:13], a[0]})
                            3'b000: g_cmd <= wd;
                            3'b001: case (g_cmd[2:0])
                                        3'd0: g_r0 <= wd; 3'd1: g_r1 <= wd; 3'd2: g_r2 <= wd; 3'd3: g_r3 <= wd;
                                        3'd4: g_r4 <= wd; 3'd5: g_r5 <= wd; 3'd6: g_r6 <= wd; default: g_r7 <= wd;
                                    endcase
                            3'b010: if (cart != 4'd10) mir_q <= wd[0] ? 3'd1 : 3'd0;
                            3'b100: irq_lat <= wd;
                            3'b101: irq_cnt <= 8'd0;                                        // reload at the next clock
                            3'b110: begin irq_en <= 1'b0; irq_q <= 1'b0; end
                            3'b111: irq_en <= 1'b1;
                            default: ;
                        endcase
                end
            endcase
        end
        // ---- MMC3 counter: a PPU A12 rise after >= 3 M2 falls with A12 low #unverified (Sharp MMC3 rule)
        if (is_mmc3) begin
            if (ppu_0_o.vaddr[12]) a12_low <= 2'd0;
            else if (m2_fall && a12_low != 2'd3) a12_low <= a12_low + 2'd1;
            if (ppu_0_o.vaddr[12] && a12_low == 2'd3) begin
                if (irq_cnt == 8'd0) begin irq_cnt <= irq_lat; if (irq_lat == 8'd0 && irq_en) irq_q <= 1'b1; end
                else begin irq_cnt <= irq_cnt - 8'd1; if (irq_cnt == 8'd1 && irq_en) irq_q <= 1'b1; end
            end
        end
        // ---- MMC2 latches: after a pattern read of $xFD8-$xFDF (FD) / $xFE8-$xFEF (FE); A12 picks latch 0 / 1
        if (cart == 4'd7 && ppu_rd_end && ppu_0_o.vaddr[13] == 1'b0 && ppu_0_o.vaddr[11:4] == 8'hFD && ppu_0_o.vaddr[3])
            if (ppu_0_o.vaddr[12]) e_l1 <= 1'b1; else e_l0 <= 1'b1;
        if (cart == 4'd7 && ppu_rd_end && ppu_0_o.vaddr[13] == 1'b0 && ppu_0_o.vaddr[11:4] == 8'hFE && ppu_0_o.vaddr[3])
            if (ppu_0_o.vaddr[12]) e_l1 <= 1'b0; else e_l0 <= 1'b0;
    end
end

//----------------------------------------------------------------------------------------------- cart CPU memory
wire [7:0] win  = a[14:13] == 2'd0 ? pw0 : a[14:13] == 2'd1 ? pw1 : a[14:13] == 2'd2 ? pw2 : pw3;
wire [7:0] bank = win & prg_mask;
assign rom0_a = {bank[4:0], a[12:0]};

wire cwram = a[15:13] == 3'b000;                        // $0000-$07FF mirror $1800
wire cwr6  = wram6 && a[15:13] == 3'b011;               // $6000-$7FFF
assign pr_i[0].a_addr = 16'(a[10:0]);  assign pr_i[0].a_d = wd; assign pr_i[0].a_we = wr_cyc && cwram;
assign pr_i[0].b_addr = '0;            assign pr_i[0].b_d = '0; assign pr_i[0].b_we = 1'b0;    // unused
assign pr_i[6].a_addr = 16'(a[12:0]);  assign pr_i[6].a_d = wd; assign pr_i[6].a_we = wr_cyc && cwr6;
assign pr_i[6].b_addr = '0;            assign pr_i[6].b_d = '0; assign pr_i[6].b_we = 1'b0;    // E board NVRAM: dispatcher

logic [7:0] bus_q = 8'hFF;
logic [7:0] rd;
always_comb begin
    rd = bus_q;
    if (a[15])                rd = cart_present ? rom0_d : 8'hFF;
    else if (cwram)           rd = pr_o[0].a_q;
    else if (ppu_cs)          rd = ppu_dq;
    else if (a == 16'h4016)   rd = r4016;
    else if (a == 16'h4017)   rd = r4017;
    else if (cwr6)            rd = pr_o[6].a_q;
end
always_ff @(posedge clk) if (ce_cpu) bus_q <= rw ? rd : wd;

assign rp2a03_0_i.reset   = cart_rst;
assign rp2a03_0_i.ce      = ce_cpu;
assign rp2a03_0_i.nmi_n   = ppu_0_o.int_n;
assign rp2a03_0_i.ext_din = rd;
assign rp2a03_0_i.irq_n   = !irq_q;                     // MMC3

//----------------------------------------------------------------------------------------------- PPU memory
wire [13:0] va     = ppu_0_o.vaddr;
wire        pa_chr = va[13] == 1'b0;

// nametables (block 2, 4K): page = mirroring of va[11:10]; four-screen uses the cart's 2K (pages 2 / 3)
logic [1:0] ntp;
always_comb
    case (mir)
        3'd0:    ntp = {1'b0, va[10]};
        3'd1:    ntp = {1'b0, va[11]};
        3'd2:    ntp = 2'd0;
        3'd3:    ntp = 2'd1;
        default: ntp = va[11:10];
    endcase
assign pr_i[2].a_addr = 16'({ntp, va[9:0]}); assign pr_i[2].a_d = ppu_0_o.vd_o;
assign pr_i[2].a_we   = !ppu_0_o.wr_n && va[13] && va[13:8] != 6'h3F;
assign pr_i[2].b_addr = '0; assign pr_i[2].b_d = '0; assign pr_i[2].b_we = 1'b0;

// CHR RAM (block 3, 8K): 1K unit & 7
wire [7:0] cw_rd = cw[va[12:10]];
wire       cr_rd = cr[va[12:10]];
assign pr_i[3].a_addr = 16'({cw_rd[2:0], va[9:0]}); assign pr_i[3].a_d = ppu_0_o.vd_o;
assign pr_i[3].a_we   = !ppu_0_o.wr_n && pa_chr && cr_rd;
assign pr_i[3].b_addr = '0; assign pr_i[3].b_d = '0; assign pr_i[3].b_we = 1'b0;

// CHR ROM via the dispatcher's cache in cart-relative offsets (base added on the DDR3 side, flushed on a swap)
wire [7:0] cw_la = cw[ppu_0_o.la_addr[12:10]];
wire [7:0] cw_sw = cw[chr_sw_addr[12:10]];
assign chr_en    = !chr_ram_all;
assign chr_rd_ix = {7'd0, cw_rd & chr_mask, va[9:0]};
assign chr_la_ix = {7'd0, cw_la & chr_mask, ppu_0_o.la_addr[9:0]};
assign chr_sw_ix = {7'd0, cw_sw & chr_mask, chr_sw_addr[9:0]};
assign ppu_0_i.vd_i = pa_chr ? (cr_rd ? pr_o[3].a_q : chr_q) : pr_o[2].a_q;
// a CHR ROM read in progress waits until the cache confirms its row: chr_hit is one clock behind chr_rd_ix, so a
// changed address waits one clock for its check
logic [24:0] rd_ix_q = 25'd0;
always_ff @(posedge clk) rd_ix_q <= chr_rd_ix;
assign chr_wait = !ppu_0_o.rd_n && pa_chr && !cr_rd && (!chr_hit || chr_rd_ix != rd_ix_q);

//----------------------------------------------------------------------------------------------- BIOS Z80 bus (real time)
wire [15:0] za    = z80_0_o.a;
wire        z_mem = !z80_0_o.mreq_n && z80_0_o.rfsh_n;
wire        z_wr  = z_mem && !z80_0_o.wr_n;
wire        z_io  = !z80_0_o.iorq_n && z80_0_o.m1_n;
wire        z_ird = z_io && !z80_0_o.rd_n;
wire        z_iwr = z_io && !z80_0_o.wr_n;
wire        z_ack = !z80_0_o.iorq_n && !z80_0_o.m1_n;
logic       z_iwr_q = 1'b0, z_ird_q = 1'b0;
always_ff @(posedge clk) begin z_iwr_q <= z_iwr; z_ird_q <= z_ird; end
wire        z_iwr_go = z_iwr && !z_iwr_q;
wire        z_ird_go = z_ird && !z_ird_q;

wire r_bios = za[15:14] == 2'b00;                       // $0000-$3FFF
wire r_8v   = za[15:11] == 5'b10000;                    // $8000-$87FF
wire r_8w   = za[15:11] == 5'b10001;                    // $8800-$8FFF
wire r_vram = za[15:11] == 5'b10010;                    // $9000-$97FF
wire r_inst = za[15:13] == 3'b110;                      // $C000-$DFFF
wire r_prot = za[15:13] == 3'b111;                      // $E000-$FFFF

// Z80 code: BIOS variant bsel from biosz (64K-aligned: low 16 bits of the role base); INST ROM at biosz 0xC000
assign biosz_a = r_bios ? z80_base[15:0] + {bsel, za[13:0]} : {3'b110, za[12:0]};

// RAMs: 8V block 1, 8W block 4 (UP8W low: 1K mirrored), 8R video RAM block 5 port A (writes only while SDCS)
wire [10:0] a8w = up8w ? za[10:0] : {1'b0, za[9:0]};
assign pr_i[1].a_addr = 16'(za[10:0]); assign pr_i[1].a_d = z80_0_o.dout; assign pr_i[1].a_we = z_wr && r_8v;
assign pr_i[1].b_addr = '0;            assign pr_i[1].b_d = '0;           assign pr_i[1].b_we = 1'b0;
assign pr_i[4].a_addr = 16'(a8w);      assign pr_i[4].a_d = z80_0_o.dout; assign pr_i[4].a_we = z_wr && r_8w;
assign pr_i[4].b_addr = '0;            assign pr_i[4].b_d = '0;           assign pr_i[4].b_we = 1'b0;
assign pr_i[5].a_addr = 16'(za[10:0]); assign pr_i[5].a_d = z80_0_o.dout; assign pr_i[5].a_we = z_wr && r_vram && sdcs;

// RP5H01 port ($E000, cart slot 0 only): write D4 TEST, D3 CLOCK, D0 /RESET; read D4 = ~counter, D3 = data, rest 0xE7
logic [2:0] sec_q;                                      // {test, clock, reset}
logic       sec_wr_done = 1'b0;
logic       int_det;
wire  [7:0] prot_d = cart_present ? (8'hE7 | {3'd0, !rp5h01_0_o.counter, rp5h01_0_o.data, 3'd0}) : 8'hE7;
assign rp5h01_0_i.por    = reset;
assign rp5h01_0_i.ce_n   = 1'b0;                        // enabled
assign rp5h01_0_i.test   = sec_q[2];
assign rp5h01_0_i.clock  = sec_q[1];
assign rp5h01_0_i.reset  = sec_q[0];
assign rp5h01_0_i.rom_we = 1'b0;                        // data bytes: loaded by the dispatcher from the download
assign rp5h01_0_i.rom_a  = 4'd0;
assign rp5h01_0_i.rom_d  = 8'd0;

wire [7:0] bios_keys = in_ports[7:0] & 8'hF7;           // bit 3 = INT DETECT (high = no PPU interrupt since DETECT CLR)
logic [7:0] zd;
always_comb begin
    zd = 8'hFF;
    if (z_ack)                zd = 8'hFF;               // interrupt acknowledge: RST 38
    else if (z_io)
        case (za[7:0])
            8'h00:   zd = bios_keys | {4'd0, !int_det, 3'd0};
            8'h01:   zd = in_ports[31:24];
            8'h02:   zd = in_ports[39:32];
            8'h03:   zd = 8'h00;
            default: zd = 8'hFF;
        endcase
    else if (r_bios)          zd = biosz_d;
    else if (r_inst)          zd = cart_present ? biosz_d : 8'hFF;
    else if (r_8v)            zd = pr_o[1].a_q;
    else if (r_8w)            zd = pr_o[4].a_q;
    else if (r_vram)          zd = pr_o[5].a_q;
    else if (r_prot)          zd = prot_d;
end

// top-screen vblank: watchdog reset / NMI (LS161A, sheet 1); not while paused
logic       tx_vb_go;
logic [3:0] z_rst_n = 4'd0;                             // watchdog reset: 16 Z80 clocks low
logic [3:0] z_nmi_n = 4'd0;                             // NMI pulse: 16 Z80 clocks
logic       ppu_int_q = 1'b1, q2r_q = 1'b0;
always_ff @(posedge clk) begin
    ppu_int_q <= ppu_0_o.int_n;
    q2r_q     <= q2[2];
    if (reset) begin
        q1 <= 8'd0; q2 <= 8'd0; sec_q <= 3'b001; int_det <= 1'b0; z_rst_n <= 4'd0; z_nmi_n <= 4'd0;
        ppu_res <= 1'b0; ppu_res_n <= 6'd0;
    end else begin
        if (z_iwr_go && za[7:4] == 4'h0) begin
            if (!za[3]) q1[za[2:0]] <= z80_0_o.dout[0];
            else        q2[za[2:0]] <= z80_0_o.dout[0];
        end
        if (q2[2] && !q2r_q) begin ppu_res <= 1'b1; ppu_res_n <= 6'h3F; end
        else if (ppu_res && ce_m) begin ppu_res_n <= ppu_res_n - 6'd1; if (ppu_res_n == 6'd1) ppu_res <= 1'b0; end
        if (z_ird_go && za[7:0] == 8'h03) int_det <= 1'b0;                          // DETECT CLR
        if (ppu_int_q && !ppu_0_o.int_n) int_det <= 1'b1;                           // PPU /NMI asserted
        // RP5H01 pins: taken once per write, after the cart is on chip (the swap re-inits the chip first)
        if (!z_wr) sec_wr_done <= 1'b0;
        else if (r_prot && !inst_busy && !sec_wr_done) begin
            sec_wr_done <= 1'b1;
            if (cart_present) sec_q <= {z80_0_o.dout[4], z80_0_o.dout[3], !z80_0_o.dout[0]};
        end
        if (tx_vb_go && !pause) begin
            if (!dog_di && !nmi_en) z_rst_n <= 4'd15;
            else if (nmi_en)        z_nmi_n <= 4'd15;
        end
        if (ce_z && z_rst_n != 4'd0) z_rst_n <= z_rst_n - 4'd1;
        if (ce_z && z_nmi_n != 4'd0) z_nmi_n <= z_nmi_n - 4'd1;
    end
end

assign z80_0_i.reset_n = !reset && z_rst_n == 4'd0;
// the selected cart is still being copied: an access to its INST ROM / RP5H01 port stretches until it is on chip. The
// pool's z80r slot has no WAIT pin, so the Z80's clock enable stops instead (the access holds, as with WAIT).
wire  z_stall = inst_busy && z_mem && (r_inst || r_prot);
assign z80_0_i.ce      = ce_z && !pause && !z_stall;
assign z80_0_i.wait_n  = 1'b1;
assign z80_0_i.int_n   = 1'b1;
assign z80_0_i.nmi_n   = z_nmi_n == 4'd0;
assign z80_0_i.di      = zd;

//----------------------------------------------------------------------------------------------- menu screen (real time)
// 32 x 30 tiles, 3 bpp, 1024 characters, 32 colour sets; 256-colour PROM palette (stored inverted; weights 0x0E / 0x1F /
// 0x43 / 0x8F). Raster #unverified: 320 x 262 at 5.04 MHz = 60.11 Hz, 256 x 240 visible. CRT Flip: rotated 180.
localparam int TX_HT = 320, TX_VT = 262;
logic [8:0] tx_h = 9'd0, tx_v = 9'd0;
always_ff @(posedge clk) if (ce_t) begin
    tx_h <= (tx_h == 9'(TX_HT - 1)) ? 9'd0 : tx_h + 9'd1;
    if (tx_h == 9'(TX_HT - 1)) tx_v <= (tx_v == 9'(TX_VT - 1)) ? 9'd0 : tx_v + 9'd1;
end
assign tx_vb_go = ce_t && tx_h == 9'd0 && tx_v == 9'd240;

// tile fetch 4 dots ahead: video RAM 2t / 2t+1 (block 5 B: code[7:0], {colour[4:0], code[10:8]}), then the 3 plane
// bytes from bchr; shifters load at each tile start.
wire  [8:0] nh   = (tx_h >= 9'(TX_HT - 4)) ? tx_h + 9'd4 - 9'(TX_HT) : tx_h + 9'd4;
wire  [8:0] nv   = (tx_h >= 9'(TX_HT - 4)) ? ((tx_v == 9'(TX_VT - 1)) ? 9'd0 : tx_v + 9'd1) : tx_v;
wire  [8:0] sv   = (crt_flip && nv < 9'd240) ? 9'd239 - nv : nv;            // source line of the fetched tile
logic       flip_q = 1'b0;                              // flip state of the tile in the shifters
logic [2:0] rq_n = 3'd0;                                // fetch step (0 = idle)
logic [7:0] nx0, nx1, nx2, nxc, code_lo;
logic [9:0] code;
logic [7:0] sh0, sh1, sh2, shc;
logic [4:0] rq_col, rq_row; logic [2:0] rq_line;
always_ff @(posedge clk) begin
    if (ce_t && nh[2:0] == 3'd0) begin
        rq_n <= 3'd1; rq_col <= crt_flip ? ~nh[7:3] : nh[7:3]; rq_row <= sv[7:3]; rq_line <= sv[2:0];
    end else if (rq_n != 3'd0) rq_n <= rq_n + 3'd1;     // 1..7, wraps to 0
    case (rq_n)
        3'd2: code_lo <= pr_o[5].b_q;
        3'd3: begin code <= {pr_o[5].b_q[1:0], code_lo}; nxc <= {3'd0, pr_o[5].b_q[7:3]}; end
        3'd5: nx0 <= bchr_d;
        3'd6: nx1 <= bchr_d;
        3'd7: nx2 <= bchr_d;
        default: ;
    endcase
    if (ce_t) begin
        if (tx_h[2:0] == 3'd0) begin sh0 <= nx0; sh1 <= nx1; sh2 <= nx2; shc <= nxc; flip_q <= crt_flip; end
        else if (flip_q) begin sh0 <= {1'b0, sh0[7:1]}; sh1 <= {1'b0, sh1[7:1]}; sh2 <= {1'b0, sh2[7:1]}; end
        else             begin sh0 <= {sh0[6:0], 1'b0}; sh1 <= {sh1[6:0], 1'b0}; sh2 <= {sh2[6:0], 1'b0}; end
    end
end
// step 1: address 2t, step 2: 2t+1 (block 5 port B); steps 4 / 5 / 6: plane 0 / 1 / 2 of the registered code
assign pr_i[5].b_addr = 16'({rq_row, rq_col, rq_n != 3'd1});
assign pr_i[5].b_d    = '0;
assign pr_i[5].b_we   = 1'b0;
wire  [1:0] rq_pl = (rq_n == 3'd4) ? 2'd0 : (rq_n == 3'd5) ? 2'd1 : 2'd2;
assign bchr_a = bch_base[14:0] + {rq_pl, code, rq_line};
// pixel index (plane 0 = MSB), palette lookup over three clocks (block 7: R at 0, G at 256, B at 512)
wire [7:0] tx_idx = flip_q ? {shc[4:0], sh0[0], sh1[0], sh2[0]} : {shc[4:0], sh0[7], sh1[7], sh2[7]};
logic [7:0] idx_q; logic [1:0] pl_n = 2'd0;
logic [3:0] pr_r, pr_g, pr_b;
always_ff @(posedge clk) begin
    if (ce_t) begin idx_q <= tx_idx; pl_n <= 2'd1; end
    else if (pl_n != 2'd0) pl_n <= (pl_n == 2'd3) ? 2'd0 : pl_n + 2'd1;
    if (pl_n == 2'd2) begin pr_r <= ~pr_o[7].a_q[3:0]; pr_g <= ~pr_o[7].b_q[3:0]; end
    if (pl_n == 2'd3) pr_b <= ~pr_o[7].a_q[3:0];
end
assign pr_i[7].a_addr = 16'({pl_n >= 2'd2 ? 2'd2 : 2'd0, idx_q});
assign pr_i[7].a_d    = '0; assign pr_i[7].a_we = 1'b0;   // the dispatcher fills it during the download
assign pr_i[7].b_addr = 16'({2'd1, idx_q});
assign pr_i[7].b_d    = '0; assign pr_i[7].b_we = 1'b0;

function automatic logic [7:0] dac(input logic [3:0] v);
    dac = (v[0] ? 8'h0E : 8'h00) + (v[1] ? 8'h1F : 8'h00) + (v[2] ? 8'h43 : 8'h00) + (v[3] ? 8'h8F : 8'h00);
endfunction

// pipeline: tile data loads at dot 8n, its first pixel index at 8n + 1, the RGB register at 8n + 2 -> the timing
// registered at the same ce is that of dot (h - 2).
logic [7:0] tx_r, tx_g, tx_b;
logic       tx_hb, tx_vb, tx_hs, tx_vs;
wire  [8:0] hd = (tx_h >= 9'd2) ? tx_h - 9'd2 : tx_h + 9'(TX_HT - 2);
wire  [8:0] vd = (tx_h >= 9'd2) ? tx_v : ((tx_v == 9'd0) ? 9'(TX_VT - 1) : tx_v - 9'd1);
wire        tx_blk = sdcs;
always_ff @(posedge clk) if (ce_t) begin
    tx_hb  <= hd >= 9'd256;
    tx_vb  <= vd >= 9'd240;
    tx_hs  <= hd >= 9'd272 && hd < 9'd296;              // #unverified
    tx_vs  <= vd >= 9'd244 && vd < 9'd247;              // #unverified
    tx_r   <= tx_blk ? 8'd0 : dac(pr_r);
    tx_g   <= tx_blk ? 8'd0 : dac(pr_g);
    tx_b   <= tx_blk ? 8'd0 : dac(pr_b);
end
assign menu_ce      = ce_t;
assign menu_r       = tx_r;
assign menu_g       = tx_g;
assign menu_b       = tx_b;
assign menu_hs      = tx_hs;
assign menu_vs      = tx_vs;
assign menu_hblank  = tx_hb;
assign menu_vblank  = tx_vb;

//----------------------------------------------------------------------------------------------- game screen / mode
// Single BIOS: game_mode toggles on each DISP MASK 0 -> 1.
logic dm_q = 1'b0, gm = 1'b0;
always_ff @(posedge clk) begin
    dm_q <= dispmask;
    if (reset) gm <= 1'b0;
    else if (dispmask && !dm_q) gm <= ~gm;
end
assign single_out = single;
assign game_mode  = gm;

// the PPU's blanking shows 283 x 243 (backdrop borders); the outputs keep 256 x 240. DISP MASK blanks the picture.
// crosshair (gun sets, xhair_en): a white + of arm 4 around the gun position, drawn after the photodiode's view
wire [8:0] xdx = pic_x - gun_x, xdy = crop_y - gun_y;
wire       xh  = xhair_en && is_gun && pic_on &&
                 ((xdx == 9'd0 && (xdy <= 9'd4 || xdy >= 9'd508)) || (xdy == 9'd0 && (xdx <= 9'd4 || xdx >= 9'd508)));
wire       blank_g = dispmask && !single;
assign ce_pix       = ppu_0_o.pix_ce;
assign video_r      = xh ? 8'hFF : blank_g ? 8'd0 : ppu_0_o.r8;
assign video_g      = xh ? 8'hFF : blank_g ? 8'd0 : ppu_0_o.g8;
assign video_b      = xh ? 8'hFF : blank_g ? 8'd0 : ppu_0_o.b8;
assign video_hs     = ppu_0_o.hsync;
assign video_vs     = ppu_0_o.vsync;
assign video_hblank = ppu_0_o.hblank || crop_x < 9'd17 || crop_x >= 9'd273;
assign video_vblank = ppu_0_o.vblank || crop_y >= 9'd240;

// Sound #unverified: AUX A / B mixed 3 : 5, 31.5 Hz high-pass, low-pass poles 1268 / 7397 Hz (Vs. MDS-02 values until
// PCH1-CPU sheet 4 is read); one step per CPU cycle, k = 1 - exp(-2 pi f / fs) in Q20. Muted while SOUND MASK.
logic [19:0] snd_x = 20'd0;
always_ff @(posedge clk) snd_x <= {4'd0, rp2a03_0_o.aux_a} * 20'd3 + {4'd0, rp2a03_0_o.aux_b} * 20'd5;
logic signed [47:0] snd_hp = 48'sd0, snd_lp1 = 48'sd0, snd_lp2 = 48'sd0;     // Q20
wire  signed [47:0] snd_xq = {8'd0, snd_x, 20'd0};
wire  signed [47:0] snd_ac = snd_xq - snd_hp;                                 // after the coupling capacitor
always_ff @(posedge clk) begin
    if (reset) begin
        snd_hp <= snd_xq; snd_lp1 <= 48'sd0; snd_lp2 <= 48'sd0;
    end else if (ce_cpu) begin
        snd_hp  <= snd_hp  + (snd_ac >>> 20) * 48'sd116;                     // 31.5 Hz
        snd_lp1 <= snd_lp1 + ((snd_ac - snd_lp1) >>> 20) * 48'sd4659;        // 1268 Hz
        snd_lp2 <= snd_lp2 + ((snd_lp1 - snd_lp2) >>> 20) * 48'sd26878;      // 7397 Hz
    end
end
wire signed [27:0] snd_y = 28'(snd_lp2 >>> 22);
wire signed [15:0] snd_o = (snd_y > 28'sd32767) ? 16'sd32767 : (snd_y < -28'sd32768) ? 16'sh8000 : snd_y[15:0];
assign audio_l = snd_on ? snd_o : 16'sd0;
assign audio_r = snd_on ? snd_o : 16'sd0;

`ifdef VERILATOR
integer chr_frames = 0;
logic   chr_vb_q = 1'b0;
always_ff @(posedge clk) begin
    chr_vb_q <= ppu_0_o.vblank;
    if (ppu_0_o.vblank && !chr_vb_q) begin
        chr_frames <= chr_frames + 1;
        if (chr_frames % 60 == 59) $display("pc10 frame %0d: q1 %h q2 %h pc z80 %h cart %h", chr_frames + 1, q1, q2, za, a);
    end
end
`endif

endmodule
