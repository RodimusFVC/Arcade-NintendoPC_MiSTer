//============================================================================
//  rp5h01.sv - Ricoh RP5H01 serial security PROM (64 x 1 bit + 8 bit, 6 / 7-bit address counter)
//  Copyright (C) 2026 Rodimus
//
//  Own design from the behaviour of MAME's rp5h01_device (src/devices/machine/rp5h01.cpp / .h, BSD-3-Clause,
//  copyright-holder Nicola Salmoria); see LICENSE. MAME stores the 72-bit PROM as a 128-bit overdump (16 bytes),
//  and so does this chip (rom_we / rom_a / rom_d, loaded from the MRA).
//
//  Pins are levels, sampled every clk. While /CE is high the chip ignores every pin and both outputs read 1 (high
//  impedance). While enabled, in MAME's call order (the PC-10 BIOS writes TEST, CLOCK and RESET in one store):
//    TEST  -> counter mode (1 = 7-bit, 0 = 6-bit)
//    CLOCK -> 1 -> 0 edge: counter + 1
//    RESET -> 0 -> 1 edge: counter = 0
//    CS    -> high: counter = 0
//  The remembered CLOCK / RESET levels update only while enabled (MAME returns before storing them otherwise).
//  DATA = bit (7 - counter[2:0]) of PROM byte (counter & mode) >> 3; COUNTER OUT = counter bit 5.
//  MAME keeps the counter in an int: only its low 7 bits are ever observable, so 7 bits here.
//  por = device reset (MAME device_reset): counter 0, 6-bit mode, remembered CLOCK / RESET low. The PROM is not reset;
//  power-up contents = MAME's unprogrammed pattern s_initial_data.
//============================================================================
module rp5h01
(
    input  logic       clk,
    input  logic       por,
    input  logic       ce_n,
    input  logic       reset,
    input  logic       cs,
    input  logic       clock,
    input  logic       test,
    input  logic       rom_we,
    input  logic [3:0] rom_a,
    input  logic [7:0] rom_d,
    output logic       data,
    output logic       counter
);

logic [6:0] cnt = 7'd0;
logic       mode7 = 1'b0;
logic       old_reset = 1'b0, old_clock = 1'b0;
logic [15:0][7:0] rom = {8'h00, 8'h00, 8'hFF, 8'hFF, 8'h00, 8'h00, 8'hFF, 8'hFF,
                         8'hFF, 8'hFF, 8'hFF, 8'hFF, 8'hFF, 8'hFF, 8'hFF, 8'hFF};   // [15] first: byte n = rom[n]

wire en = !ce_n;

logic [6:0] nxt;
always_comb begin
    nxt = cnt;
    if (old_clock && !clock) nxt = cnt + 7'd1;
    if (!old_reset && reset) nxt = 7'd0;
    if (cs)                  nxt = 7'd0;
end

always_ff @(posedge clk) begin
    if (por) begin
        cnt <= 7'd0; mode7 <= 1'b0; old_reset <= 1'b0; old_clock <= 1'b0;
    end else if (en) begin
        mode7     <= test;
        cnt       <= nxt;
        old_clock <= clock;
        old_reset <= reset;
    end
    if (rom_we) rom[rom_a] <= rom_d;
end

wire [3:0] bi  = {cnt[6] & mode7, cnt[5:3]};            // byte = (counter & mode) >> 3
wire [7:0] byt = rom[bi];
assign data    = en ? byt[3'd7 - cnt[2:0]] : 1'b1;
assign counter = en ? cnt[5] : 1'b1;

endmodule
