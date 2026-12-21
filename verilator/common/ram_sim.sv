// Behavioural stand-ins for rtl/ram_rom/*.vhd (ports match the VHDL entities); sim only
module dpram_dc #(parameter string init_file=" ", parameter int widthad_a=8, parameter int width_a=8,
                  parameter string outdata_reg_a="UNREGISTERED", parameter string outdata_reg_b="UNREGISTERED")
(
    input  [widthad_a-1:0] address_a,
    input  [widthad_a-1:0] address_b,
    input                  clock_a,
    input                  clock_b,
    input  [width_a-1:0]   data_a,
    input  [width_a-1:0]   data_b,
    input                  wren_a,
    input                  wren_b,
    input  [width_a/8-1:0] byteena_a,
    input  [width_a/8-1:0] byteena_b,
    output reg [width_a-1:0] q_a,
    output reg [width_a-1:0] q_b
);
    reg [width_a-1:0] mem [2**widthad_a];
    // +ram_coll: a read on one port of the address the other port writes in the same clock returns garbage (Cyclone V
    // M10K: cross-port read-during-write is undefined; without the plusarg the read returns the old data, which hides
    // the hazard). The first 4 collisions of each RAM are printed with its instance path.
    bit          coll_en;
    reg   [31:0] coll_lfsr = 32'hACE1_2468;
    integer      coll_n = 0;
    initial coll_en = $test$plusargs("ram_coll") != 0;
    always @(posedge clock_a) coll_lfsr <= {coll_lfsr[30:0], coll_lfsr[31] ^ coll_lfsr[21] ^ coll_lfsr[1] ^ coll_lfsr[0]};
    wire coll_a = coll_en && wren_b && address_b == address_a;      // port A reads what port B writes
    wire coll_b = coll_en && wren_a && address_a == address_b;
    wire [((width_a + 31) / 32) * 32 - 1:0] junk_w = {((width_a + 31) / 32){coll_lfsr}};
    wire [width_a-1:0] junk = junk_w[width_a-1:0];
    always @(posedge clock_a) if (coll_a || coll_b) begin
        coll_n <= coll_n + 1;
        if (coll_n < 4) $display("ram_coll: %m address %0h (%s reads while %s writes)", address_a, coll_a ? "A" : "B", coll_a ? "B" : "A");
    end
    // Byte enables as rtl/ram_rom/dpram_dc.sv (merged 2026-10-27 from the Exidy / Phoenix copies). An unconnected
    // byteena port reads 0 here, while dpram_dc.sv defaults it to all ones, so 0 = all bytes. width_a < 8 has no
    // byte lanes: whole-word writes, as before.
    generate if (width_a < 8) begin : g_word
        always @(posedge clock_a) begin if (wren_a) mem[address_a] <= data_a; q_a <= coll_a ? junk : mem[address_a]; end
        always @(posedge clock_b) begin if (wren_b) mem[address_b] <= data_b; q_b <= coll_b ? junk : mem[address_b]; end
    end else begin : g_bytes
        // Enable k covers bits [k*BS +: BS], the last one also the remainder (width_a 9 / 12: one enable, all bits),
        // as dpram_dc.sv's bmask. (2026-10-27: was 8-bit lanes only, which dropped bits above 7 of 9 / 12-bit RAMs.)
        localparam int BEW = width_a / 8, BS = width_a / BEW;
        wire [BEW-1:0] be_a = byteena_a == 0 ? {BEW{1'b1}} : byteena_a;
        wire [BEW-1:0] be_b = byteena_b == 0 ? {BEW{1'b1}} : byteena_b;
        function automatic [width_a-1:0] bmask(input [BEW-1:0] be);
            for (int k = 0; k < width_a; k++) bmask[k] = be[(k / BS < BEW) ? (k / BS) : (BEW - 1)];
        endfunction
        wire [width_a-1:0] ma = bmask(be_a), mb = bmask(be_b);
        always @(posedge clock_a) begin
            if (wren_a) mem[address_a] <= (mem[address_a] & ~ma) | (data_a & ma);
            q_a <= coll_a ? junk : mem[address_a];
        end
        always @(posedge clock_b) begin
            if (wren_b) mem[address_b] <= (mem[address_b] & ~mb) | (data_b & mb);
            q_b <= coll_b ? junk : mem[address_b];
        end
    end endgenerate
endmodule

module spram #(parameter int DATA_WIDTH=8, parameter int ADDR_WIDTH=10)
(
    input                       clk,
    input      [ADDR_WIDTH-1:0] addr,
    input      [DATA_WIDTH-1:0] data,
    output reg [DATA_WIDTH-1:0] q,
    input                       we
);
    reg [DATA_WIDTH-1:0] mem [2**ADDR_WIDTH];
    always @(posedge clk) if (we) begin mem[addr] <= data; q <= data; end else q <= mem[addr];
endmodule
