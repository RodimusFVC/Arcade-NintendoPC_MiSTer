// rp2c0xsv_rgb - palette ROM + emphasis for the RGB PPUs (2C03 / 2C04 / 2C05).
// Own design 2026-12-18 (Copyright (C) 2026 Rodimus, MIT licence, ../LICENSE). No Nintendo data in this file: the
// 64 x 3 x 3-bit palette is loaded from the MAME palette ROM (rp2c0x.pal / rp2c04-000x.pal, 0xC0 bytes, 3 bytes
// per colour, values 0-7) through pal_we / pal_a / pal_d by the MRA, like every other ROM.
//   byte order per colour: R, G, B  #unverified (to be confirmed against the MAME copy in phase 2)
// Emphasis on the RGB chips forces the emphasised channel to full (7), PPU_palettes.wiki 'RGB emphasis';
// emph[0] = PPUMASK bit 5 (red), [1] = bit 6 (green), [2] = bit 7 (blue).
// MODEL 0 (RP2C02) is composite on the real chip: here it gets the same RGB path, emphasis not modelled darkening.
// 8-bit expansion C = 255 * DAC / 7 (PPU_palettes.wiki). Output is registered (one clk after col / emph).
`default_nettype none
module rp2c0xsv_rgb #(
    parameter integer MODEL = 1
) (
    input  wire        clk,
    input  wire        pal_we,
    input  wire [7:0]  pal_a,
    /* verilator lint_off UNUSED */
    input  wire [7:0]  pal_d,        // values 0-7 (bits 7:3 ignored)
    /* verilator lint_on UNUSED */
    input  wire [5:0]  col,
    input  wire [2:0]  emph,
    output reg  [2:0]  r,
    output reg  [2:0]  g,
    output reg  [2:0]  b,
    output reg  [7:0]  r8,
    output reg  [7:0]  g8,
    output reg  [7:0]  b8
);
    reg [2:0] rom_r [0:63];
    reg [2:0] rom_g [0:63];
    reg [2:0] rom_b [0:63];

    wire [7:0] ld_col8 = pal_a / 8'd3;
    wire [5:0] ld_col  = ld_col8[5:0];
    /* verilator lint_off UNUSED */
    wire [7:0] ld_rem8 = pal_a - (ld_col8 * 8'd3);   // only [1:0] used
    /* verilator lint_on UNUSED */
    wire [1:0] ld_ch   = ld_rem8[1:0];

    always @(posedge clk) begin
        if (pal_we && pal_a < 8'd192) begin
            case (ld_ch)
                2'd0: rom_r[ld_col] <= pal_d[2:0];
                2'd1: rom_g[ld_col] <= pal_d[2:0];
                default: rom_b[ld_col] <= pal_d[2:0];
            endcase
        end
    end

    function [7:0] expand;
        input [2:0] d;
        begin
            case (d)
                3'd0: expand = 8'd0;
                3'd1: expand = 8'd36;
                3'd2: expand = 8'd73;
                3'd3: expand = 8'd109;
                3'd4: expand = 8'd146;
                3'd5: expand = 8'd182;
                3'd6: expand = 8'd219;
                default: expand = 8'd255;
            endcase
        end
    endfunction

    reg [2:0] rr, gg, bb;
    always @* begin
        rr = rom_r[col];
        gg = rom_g[col];
        bb = rom_b[col];
        if (emph[0]) rr = 3'd7;
        if (emph[1]) gg = 3'd7;
        if (emph[2]) bb = 3'd7;
    end

    always @(posedge clk) begin
        r <= rr; g <= gg; b <= bb;
        r8 <= expand(rr); g8 <= expand(gg); b8 <= expand(bb);
    end

    // MODEL is documentation only here (all RGB parts share this path)
    wire unused_model = (MODEL == MODEL);
endmodule
`default_nettype wire
