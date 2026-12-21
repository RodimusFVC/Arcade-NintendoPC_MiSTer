//============================================================================
//  ddr_burst_mux.sv - two Avalon burst clients on one burst port (e.g. ddr_arb client A)
//  Copyright (C) 2026 Rodimus
//
//  Client 0 may read and write; client 1 only writes (a framebuffer writer such as dual_screen_layout), so every
//  returning read beat belongs to client 0. A request holds its command until accepted (busy low), a write burst
//  keeps its address at the base and gives one beat per accepted clock. The port belongs to one client per burst:
//  a write burst keeps it until its last beat, a read is one accepted command. When both clients ask, they take
//  turns.
//
//  Redistribution and use in source and synthesized forms, with or without modification, are permitted
//  provided that the above copyright notice is retained. THIS SOFTWARE IS PROVIDED "AS IS" WITHOUT WARRANTY.
//============================================================================
module ddr_burst_mux
(
    input  logic        clk,
    input  logic        reset,

    input  logic        c0_rd,
    input  logic        c0_we,
    input  logic  [7:0] c0_burstcnt,
    input  logic [28:0] c0_addr,
    input  logic [63:0] c0_din,
    input  logic  [7:0] c0_be,
    output logic        c0_busy,
    output logic [63:0] c0_dout,
    output logic        c0_dout_ready,

    input  logic        c1_we,
    input  logic  [7:0] c1_burstcnt,
    input  logic [28:0] c1_addr,
    input  logic [63:0] c1_din,
    input  logic  [7:0] c1_be,
    output logic        c1_busy,

    output logic        m_rd,
    output logic        m_we,
    output logic  [7:0] m_burstcnt,
    output logic [28:0] m_addr,
    output logic [63:0] m_din,
    output logic  [7:0] m_be,
    input  logic        m_busy,
    input  logic [63:0] m_dout,
    input  logic        m_dout_ready
);

logic [1:0] own = 2'd0;                          // 0 free, 1 client 0's write burst, 2 client 1's write burst
logic [7:0] left = 8'd0;                         // beats of that burst still to take
logic       last1 = 1'b0;                        // client 1 had the last turn

wire req0 = c0_rd || c0_we;
wire sel1 = (own == 2'd2) || (own == 2'd0 && c1_we && (!req0 || !last1));
wire acc  = (m_rd || m_we) && !m_busy;

assign m_rd       = sel1 ? 1'b0 : c0_rd;
assign m_we       = sel1 ? c1_we : c0_we;
assign m_burstcnt = sel1 ? c1_burstcnt : c0_burstcnt;
assign m_addr     = sel1 ? c1_addr : c0_addr;
assign m_din      = sel1 ? c1_din : c0_din;
assign m_be       = sel1 ? c1_be : c0_be;
assign c0_busy    = sel1 ? 1'b1 : m_busy;
assign c1_busy    = sel1 ? m_busy : 1'b1;
assign c0_dout       = m_dout;
assign c0_dout_ready = m_dout_ready;

always_ff @(posedge clk) begin
    if (reset) begin
        own <= 2'd0; left <= 8'd0; last1 <= 1'b0;
    end else if (acc) begin
        if (own == 2'd0) begin
            last1 <= sel1;
            if (m_we && m_burstcnt > 8'd1) begin own <= sel1 ? 2'd2 : 2'd1; left <= m_burstcnt - 8'd1; end
        end else begin
            left <= left - 8'd1;
            if (left == 8'd1) own <= 2'd0;
        end
    end
end

endmodule
