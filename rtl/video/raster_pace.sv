//============================================================================
//  raster_pace.sv - decouples a board's time from the display's: the board may stall, the output never does
//  Copyright (C) 2026 Rodimus
//
//  A board whose memory reads may wait (DDR3) cannot keep its fixed beam timing. Instead the whole board advances
//  only on its own clock enable (adv): when a read is not ready, the board stops for those clocks (every chip in it
//  together, so nothing inside the machine sees the wait), and it runs faster than real time the rest of the time.
//  Every dot the board produces (b_ce: its pixel clock enable, in board time) is pushed here with its data (b_d:
//  RGB, syncs, blanks, audio - any packing); the display side pops one dot per d_ce (the real dot clock) and shows
//  it unchanged, so the output is the board's own timing, DEPTH dots late at most.
//  run = the board may advance this clock: the FIFO holds fewer than HIGH dots. The display starts once START dots
//  are buffered. If the board ever falls further behind than that (underflow, counted), the display repeats the last
//  dot - syncs and blanks included, so the picture keeps its lock - and goes on as soon as dots arrive again.
//  Board clock: run gates the board's master tick, which must be able to go faster than real time (2x headroom
//  absorbs stalls); the board's dot rate when running must exceed the d_ce rate.
//
//  Redistribution and use in source and synthesized forms, with or without modification, are permitted
//  provided that the above copyright notice is retained. THIS SOFTWARE IS PROVIDED "AS IS" WITHOUT WARRANTY.
//============================================================================
module raster_pace #(
    parameter int DW    = 60,                    // dot data width
    parameter int AW    = 11,                    // FIFO depth 2^AW dots
    parameter int HIGH  = 1800,                  // board runs while fewer dots are buffered
    parameter int START = 1024                   // display starts with this many dots buffered
)
(
    input  logic          clk,
    input  logic          reset,
    input  logic          b_ce,
    input  logic [DW-1:0] b_d,
    output logic          run,
    input  logic          d_ce,
    output logic [DW-1:0] d_q,
    output logic          d_on,                  // the display is showing board dots (low: not started yet)
    output logic [15:0]   underflows,            // display dots repeated because none was buffered
    output logic [AW:0]   level                  // dots buffered now
);

logic [DW-1:0] mem [0:(1 << AW) - 1];
logic [AW-1:0] wp = '0, rp = '0;
logic [AW:0]   fill = '0;
logic          on = 1'b0;
logic [DW-1:0] rq;

wire pop  = d_ce && on && fill > (AW + 1)'(1);   // the entry pushed in the clock before is not in rq yet
wire push = b_ce && fill != (AW + 1)'(1 << AW);

always_ff @(posedge clk) begin
    if (push) mem[wp] <= b_d;
    rq <= mem[rp];
end

always_ff @(posedge clk) begin
    if (reset) begin
        wp <= '0; rp <= '0; fill <= '0; on <= 1'b0; underflows <= 16'd0;
    end else begin
        if (push) wp <= wp + 1'd1;
        if (pop)  rp <= rp + 1'd1;
        fill <= fill + {{AW{1'b0}}, push} - {{AW{1'b0}}, pop};
        if (!on && fill >= (AW + 1)'(START)) on <= 1'b1;
        if (d_ce && on && !pop) underflows <= underflows + 16'd1;
    end
end

// the dot popped at d_ce is shown from that d_ce on (rq = mem[rp] of the clock before)
always_ff @(posedge clk) if (pop) d_q <= rq;
assign run  = fill < (AW + 1)'(HIGH);
assign d_on  = on;
assign level = fill;

endmodule
