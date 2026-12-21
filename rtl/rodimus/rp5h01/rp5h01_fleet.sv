//============================================================================
//  rp5h01_fleet.sv - rp5h01 on the fleet pool types chip_pool_pkg::rp5h01_i_t / rp5h01_o_t (proposed:
//  verify/pool_type_proposal.sv). CS is not on the bus (no MAME driver drives it): tied low.
//  Copyright (C) 2026 Rodimus
//============================================================================
module rp5h01_fleet
(
    input  logic                     clk,
    input  chip_pool_pkg::rp5h01_i_t i,
    output chip_pool_pkg::rp5h01_o_t o
);
// Quartus 17: outputs through plain wires, struct fields assigned one by one
logic o_data, o_counter;
rp5h01 u (
    .clk(clk), .por(i.por), .ce_n(i.ce_n), .reset(i.reset), .cs(1'b0), .clock(i.clock), .test(i.test),
    .rom_we(i.rom_we), .rom_a(i.rom_a), .rom_d(i.rom_d), .data(o_data), .counter(o_counter)
);
assign o.data    = o_data;
assign o.counter = o_counter;
endmodule
