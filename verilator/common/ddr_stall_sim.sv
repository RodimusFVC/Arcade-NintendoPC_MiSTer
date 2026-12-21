// ddr_stall_sim.sv - sim only. From Arcade-TehkanZ80_MiSTer/verilator/board_tb.sv (2026-12-12), unchanged logic.
// Put it between a board's rom_rows / ddr_rom row port and ddr_rom_sim (LAT 0): random extra latency, port occupancy
// and screen_rotate-style contention, all at run time (plusargs below).
// ddr_stall_sim: DDR3 row-port stand-in with latency and contention, between the board's row port and
// ddr_rom_sim (LAT 0). Run-time plusargs (all optional):
//   +ddr_lat=N  answer latency, clocks from the read leaving the queue (default = parameter LAT = `DDR_LAT)
//   +ddr_rnd=N  random extra latency 0..N per read (answers stay in request order, so a slow read delays the ones
//               behind it, as on the real port)
//   +ddr_occ=N  port clocks per read (1 = one read per clock); reads wait in a queue while the port is busy
//   +ddr_sr=N   screen_rotate stand-in: during active video the port is taken N clocks out of every 8 (one write
//               per pixel, ahead of every read, as ddr_rom gives screen_rotate's writes priority)
module ddr_stall_sim #(parameter int LAT = 12)
(
    input  wire        clk,
    input  wire        active,
    input  wire        row_req,
    input  wire [24:0] row_addr,
    output logic [63:0] row_q,
    output logic       row_rdy,
    output logic       m_row_req,
    output logic [24:0] m_row_addr,
    input  wire [63:0] m_row_q,
    input  wire        m_row_rdy
);
    int lat = LAT, rnd = 0, occ = 1, sr = 0;
    initial begin
        void'($value$plusargs("ddr_lat=%d", lat));
        void'($value$plusargs("ddr_rnd=%d", rnd));
        void'($value$plusargs("ddr_occ=%d", occ));
        void'($value$plusargs("ddr_sr=%d", sr));
        $display("ddr_stall_sim: lat=%0d rnd=%0d occ=%0d sr=%0d", lat, rnd, occ, sr);
    end

    logic [24:0] qa [0:31];
    logic  [4:0] qa_wp = 5'd0, qa_rp = 5'd0;
    logic [31:0] rel [0:31];
    logic [63:0] dq  [0:31];
    logic  [4:0] rel_wp = 5'd0, rel_rp = 5'd0, dq_wp = 5'd0;
    logic [31:0] tnow = 32'd0, last_rel = 32'd0;
    int          busy = 0;

    wire blocked = sr > 0 && active && int'(tnow[2:0]) < sr;
    wire issue   = qa_rp != qa_wp && busy == 0 && !blocked;

    always_ff @(posedge clk) begin
        logic [31:0] r;
        tnow      <= tnow + 32'd1;
        m_row_req <= 1'b0;
        row_rdy   <= 1'b0;
        if (row_req) begin
            qa[qa_wp] <= row_addr;
            qa_wp     <= qa_wp + 5'd1;
        end
        if (busy > 0 && !blocked) busy <= busy - 1;
        if (issue) begin
            m_row_req  <= 1'b1;
            m_row_addr <= qa[qa_rp];
            qa_rp      <= qa_rp + 5'd1;
            busy       <= occ - 1;
            r = tnow + 32'(lat) + 32'(rnd > 0 ? $urandom_range(rnd, 0) : 0);
            if ($signed(r - last_rel) <= 0) r = last_rel + 32'd1;
            rel[rel_wp] <= r;
            last_rel    <= r;
            rel_wp      <= rel_wp + 5'd1;
        end
        if (m_row_rdy) begin
            dq[dq_wp] <= m_row_q;
            dq_wp     <= dq_wp + 5'd1;
        end
        if (rel_rp != rel_wp && dq_wp != rel_rp && $signed(tnow - rel[rel_rp]) >= 0) begin
            row_q   <= dq[rel_rp];
            row_rdy <= 1'b1;
            rel_rp  <= rel_rp + 5'd1;
        end
    end
endmodule
