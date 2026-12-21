// tb_fs: ddr_frame_store + the real ddr_arb (client A) + a DDRAM model (random BUSY, fixed read latency)
module tb_fs (
    input  logic        clk,
    input  logic        reset,
    input  logic        ce_pix,
    input  logic        freeze,
    input  logic        flip,
    input  logic [23:0] din,
    input  logic        hbl_in,
    input  logic        vbl_in,
    input  logic        busy_rnd,
    output logic [23:0] dout,
    output logic        hbl_out,
    output logic        vbl_out
);
    logic        a_rd, a_we, a_busy, a_dout_ready;
    logic  [7:0] a_burstcnt, a_be;
    logic [28:0] a_addr;
    logic [63:0] a_din, a_dout;
    ddr_frame_store #(.W(256), .H(240), .FB_BASE(32'h3A000000)) fs
    (
        .clk(clk), .reset(reset), .ce_pix(ce_pix), .freeze(freeze), .flip(flip), .din(din),
        .hbl_in(hbl_in), .vbl_in(vbl_in), .hs_in(1'b0), .vs_in(1'b0),
        .dout(dout), .hbl_out(hbl_out), .vbl_out(vbl_out), .hs_out(), .vs_out(),
        .a_rd(a_rd), .a_we(a_we), .a_burstcnt(a_burstcnt), .a_addr(a_addr), .a_din(a_din), .a_be(a_be),
        .a_busy(a_busy), .a_dout(a_dout), .a_dout_ready(a_dout_ready)
    );
    logic        D_BUSY, D_RD, D_WE, D_DR;
    logic  [7:0] D_BC, D_BE;
    logic [28:0] D_A;
    logic [63:0] D_DI, D_DO;
    ddr_arb #(.SAME_CLK(1'b1), .G_INFL(4)) arb
    (
        .clk(clk), .clk_sys(clk),
        .sr_we(1'b0), .sr_addr(29'd0), .sr_din(64'd0), .sr_be(8'd0),
        .g_rd(1'b0), .g_we(1'b0), .g_addr(29'd0), .g_din(64'd0), .g_be(8'd0), .g_busy(), .g_dout(), .g_dout_ready(),
        .a_rd(a_rd), .a_we(a_we), .a_burstcnt(a_burstcnt), .a_addr(a_addr), .a_din(a_din), .a_be(a_be),
        .a_busy(a_busy), .a_dout(a_dout), .a_dout_ready(a_dout_ready),
        .DDRAM_CLK(), .DDRAM_BUSY(D_BUSY), .DDRAM_BURSTCNT(D_BC), .DDRAM_ADDR(D_A), .DDRAM_DOUT(D_DO),
        .DDRAM_DOUT_READY(D_DR), .DDRAM_RD(D_RD), .DDRAM_DIN(D_DI), .DDRAM_BE(D_BE), .DDRAM_WE(D_WE)
    );
    // DDRAM model: 64K words around the frame store, Avalon burst semantics, reads answered LAT clocks later
    localparam int LAT = 40;
    logic [63:0] mem [0:65535];
    logic [7:0]  wr_left = 8'd0;
    logic [15:0] wr_a;
    logic [15:0] rq_a [0:255];
    logic [7:0]  rq_n [0:255];
    integer      rq_t [0:255];
    logic [7:0]  rq_wp = 8'd0, rq_rp = 8'd0, rb = 8'd0;
    integer      now = 0;
    assign D_BUSY = busy_rnd;
    always_ff @(posedge clk) begin
        now <= now + 1;
        D_DR <= 1'b0;
        if (D_WE && !D_BUSY) begin
            if (wr_left == 8'd0) begin
                mem[D_A[15:0]] <= D_DI; wr_a <= D_A[15:0] + 16'd1; wr_left <= D_BC - 8'd1;
            end else begin
                mem[wr_a] <= D_DI; wr_a <= wr_a + 16'd1; wr_left <= wr_left - 8'd1;
            end
        end
        if (D_RD && !D_BUSY) begin rq_a[rq_wp] <= D_A[15:0]; rq_n[rq_wp] <= D_BC; rq_t[rq_wp] <= now + LAT; rq_wp <= rq_wp + 8'd1; end
        if (rq_rp != rq_wp && now >= rq_t[rq_rp]) begin
            D_DR <= 1'b1; D_DO <= mem[rq_a[rq_rp] + 16'(rb)];
            if (rb + 8'd1 == rq_n[rq_rp]) begin rb <= 8'd0; rq_rp <= rq_rp + 8'd1; end else rb <= rb + 8'd1;
        end
    end
endmodule
