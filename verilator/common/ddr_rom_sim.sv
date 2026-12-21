//============================================================================
//  ddr_rom_sim.sv - simulation stand-in for the top level's ddr_rom (template switch ROM_DDR = 1): the boards'
//  ddr_row_* / ddr_byte_* ports answered from a mirror of every index-0 byte. Row reads (8 bytes, 8-byte aligned)
//  answer in request order LAT clocks after the request, at most one per clock (up to 16 in flight); the byte port
//  answers at once (byte_rdy high). Not timing-exact to DDR3: boards must not depend on the latency.
//  Copyright (C) 2026 Rodimus
//
//  Redistribution and use in source and synthesized forms, with or without modification, are permitted
//  provided that the above copyright notice is retained. THIS SOFTWARE IS PROVIDED "AS IS" WITHOUT WARRANTY.
//============================================================================
`default_nettype none

module ddr_rom_sim #(parameter int LAT = 12,      // row answer latency (clocks); IremM75 frames identical at 12 and 40
                     parameter int AW  = 22)      // mirrored index-0 bytes = 2^AW (default 4 MB)
(
    input  wire        clk,
    input  wire        ioctl_wr0,
    input  wire [24:0] ioctl_addr,
    input  wire  [7:0] ioctl_dout,

    input  wire        row_req,
    input  wire [24:0] row_addr,
    output logic [63:0] row_q,
    output logic       row_rdy,

    input  wire [24:0] byte_addr,
    output wire  [7:0] byte_q,
    output wire        byte_rdy
);

    logic [7:0] img [0:(1 << AW) - 1];
    always_ff @(posedge clk) if (ioctl_wr0) img[ioctl_addr[AW-1:0]] <= ioctl_dout;

    assign byte_q   = img[byte_addr[AW-1:0]];
    assign byte_rdy = 1'b1;

    logic [AW-1:0] rq_a [0:15];
    logic   [31:0] rq_t [0:15];
    logic    [3:0] rq_wp = 4'd0, rq_rp = 4'd0;
    logic   [31:0] tnow  = 32'd0;
    always_ff @(posedge clk) begin
        tnow    <= tnow + 32'd1;
        row_rdy <= 1'b0;
        if (row_req) begin
            rq_a[rq_wp] <= {row_addr[AW-1:3], 3'b000};
            rq_t[rq_wp] <= tnow + LAT;
            rq_wp       <= rq_wp + 4'd1;
        end
        if (rq_rp != rq_wp && $signed(tnow - rq_t[rq_rp]) >= 0) begin
            for (int k = 0; k < 8; k++) row_q[8*k +: 8] <= img[rq_a[rq_rp] + AW'(k)];
            row_rdy <= 1'b1;
            rq_rp   <= rq_rp + 4'd1;
        end
    end

endmodule
`default_nettype wire
