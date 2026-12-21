// ddram_sim.sv - sim only: the MiSTer DDRAM port (Avalon, 64-bit words, bursts) with hardware-like timing, for a
// core's real ddr_rom / ddr_arb / ddr_frame_store path. Sparse memory. Index-0 download bytes are written straight
// into it at BASE_W + ioctl_addr / 8 (as ddr_rom's own download mirror does), so the sim needs no ioctl_wait.
// Run-time plusargs (all optional):
//   +dd_lat=N        read latency, clocks from the accepted request to its first beat (default 24)
//   +dd_rnd=N        random extra latency 0..N per burst; bursts answer in order (default 0)
//   +dd_busy=P       BUSY high on P percent of clocks, at random (default 0)
//   +dd_spike=M      BUSY held M clocks ...
//   +dd_spike_every=N   ... every N clocks (other masters on the HPS SDRAM controller; default off)
// Measured on HW (IremM52 probe, 2026-12-03): single-beat reads 24-52 clocks routinely, never above 64.
module ddram_sim #(parameter [28:0] BASE_W = 29'h07800000)
(
    input  logic        clk,
    input  logic        ioctl_wr0,
    input  logic [24:0] ioctl_addr,
    input  logic  [7:0] ioctl_dout,
    output logic        DDRAM_BUSY,
    input  logic  [7:0] DDRAM_BURSTCNT,
    input  logic [28:0] DDRAM_ADDR,
    output logic [63:0] DDRAM_DOUT,
    output logic        DDRAM_DOUT_READY,
    input  logic        DDRAM_RD,
    input  logic [63:0] DDRAM_DIN,
    input  logic  [7:0] DDRAM_BE,
    input  logic        DDRAM_WE
);
    int lat = 24, rnd = 0, busy_p = 0, spike = 0, spike_every = 0;
    initial begin
        void'($value$plusargs("dd_lat=%d", lat));
        void'($value$plusargs("dd_rnd=%d", rnd));
        void'($value$plusargs("dd_busy=%d", busy_p));
        void'($value$plusargs("dd_spike=%d", spike));
        void'($value$plusargs("dd_spike_every=%d", spike_every));
        $display("ddram_sim: lat=%0d rnd=%0d busy=%0d%% spike=%0d every %0d", lat, rnd, busy_p, spike, spike_every);
    end

    logic [63:0] mem [logic [28:0]];
    function automatic logic [63:0] rdw(input logic [28:0] a);
        rdw = mem.exists(a) ? mem[a] : 64'd0;
    endfunction

    // BUSY
    int  now = 0;
    bit  busy_r = 1'b0;
    always_ff @(posedge clk) begin
        now    <= now + 1;
        busy_r <= (busy_p > 0 && $urandom_range(99, 0) < busy_p) ||
                  (spike_every > 0 && (now % spike_every) < spike);
    end
    assign DDRAM_BUSY = busy_r;

    // writes (bursts: the first beat carries the address) and the download mirror
    logic [7:0]  wr_left = 8'd0;
    logic [28:0] wr_a;
    always_ff @(posedge clk) begin
        if (ioctl_wr0) begin
            logic [63:0] w;
            w = rdw(BASE_W + 29'(ioctl_addr[24:3]));
            w[ioctl_addr[2:0] * 8 +: 8] = ioctl_dout;
            mem[BASE_W + 29'(ioctl_addr[24:3])] = w;
        end
        if (DDRAM_WE && !DDRAM_BUSY) begin
            logic [28:0] a;
            logic [63:0] w;
            a = (wr_left == 8'd0) ? DDRAM_ADDR : wr_a;
            w = rdw(a);
            for (int k = 0; k < 8; k++) if (DDRAM_BE[k]) w[k * 8 +: 8] = DDRAM_DIN[k * 8 +: 8];
            mem[a] = w;
            wr_a    <= a + 29'd1;
            wr_left <= (wr_left == 8'd0) ? DDRAM_BURSTCNT - 8'd1 : wr_left - 8'd1;
        end
    end

    // reads: queued, answered in order after lat + random, one beat per clock
    logic [28:0] rq_a [0:255];
    logic  [7:0] rq_n [0:255];
    int          rq_t [0:255];
    logic  [7:0] rq_wp = 8'd0, rq_rp = 8'd0, rb = 8'd0;
    int          last_t = 0;
    always_ff @(posedge clk) begin
        DDRAM_DOUT_READY <= 1'b0;
        if (DDRAM_RD && !DDRAM_BUSY) begin
            int t;
            t = now + lat + (rnd > 0 ? int'($urandom_range(rnd, 0)) : 0);
            if (t <= last_t) t = last_t + 1;
            rq_a[rq_wp] <= DDRAM_ADDR; rq_n[rq_wp] <= DDRAM_BURSTCNT; rq_t[rq_wp] <= t; last_t <= t;
            rq_wp <= rq_wp + 8'd1;
        end
        if (rq_rp != rq_wp && now >= rq_t[rq_rp]) begin
            DDRAM_DOUT_READY <= 1'b1;
            DDRAM_DOUT       <= rdw(rq_a[rq_rp] + 29'(rb));
            if (rb + 8'd1 == rq_n[rq_rp]) begin rb <= 8'd0; rq_rp <= rq_rp + 8'd1; end else rb <= rb + 8'd1;
        end
    end
endmodule
