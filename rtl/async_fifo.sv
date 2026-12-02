// Small gray-code async FIFO (Cummings style), 2-flop synchronizers, registered full/empty.
module async_fifo #(
  parameter int DATA_W = 32,
  parameter int ADDR_W = 3            // depth = 2**ADDR_W, ADDR_W >= 2
) (
  input  logic              wclk, wrst_n, winc,
  input  logic [DATA_W-1:0] wdata,
  output logic              wfull,
  input  logic              rclk, rrst_n, rinc,
  output logic [DATA_W-1:0] rdata,
  output logic              rempty
);
  localparam int DEPTH = 1 << ADDR_W;

  logic [DATA_W-1:0] mem [0:DEPTH-1];
  logic [ADDR_W:0]   wbin, wptr, rbin, rptr;
  logic [ADDR_W:0]   wq1_rptr, wq2_rptr, rq1_wptr, rq2_wptr;

  // pointer synchronizers
  always_ff @(posedge wclk or negedge wrst_n)
    if (!wrst_n) {wq2_rptr, wq1_rptr} <= '0;
    else         {wq2_rptr, wq1_rptr} <= {wq1_rptr, rptr};

  always_ff @(posedge rclk or negedge rrst_n)
    if (!rrst_n) {rq2_wptr, rq1_wptr} <= '0;
    else         {rq2_wptr, rq1_wptr} <= {rq1_wptr, wptr};

  // write side
  wire [ADDR_W:0] wbin_next  = wbin + (winc & ~wfull);
  wire [ADDR_W:0] wgray_next = (wbin_next >> 1) ^ wbin_next;
  wire            wfull_val  = (wgray_next == {~wq2_rptr[ADDR_W:ADDR_W-1], wq2_rptr[ADDR_W-2:0]});

  always_ff @(posedge wclk or negedge wrst_n)
    if (!wrst_n) {wbin, wptr} <= '0;
    else         {wbin, wptr} <= {wbin_next, wgray_next};

  always_ff @(posedge wclk or negedge wrst_n)
    if (!wrst_n) wfull <= 1'b0;
    else         wfull <= wfull_val;

  always_ff @(posedge wclk)
    if (winc && !wfull) mem[wbin[ADDR_W-1:0]] <= wdata;

  // read side
  wire [ADDR_W:0] rbin_next  = rbin + (rinc & ~rempty);
  wire [ADDR_W:0] rgray_next = (rbin_next >> 1) ^ rbin_next;
  wire            rempty_val = (rgray_next == rq2_wptr);

  always_ff @(posedge rclk or negedge rrst_n)
    if (!rrst_n) {rbin, rptr} <= '0;
    else         {rbin, rptr} <= {rbin_next, rgray_next};

  always_ff @(posedge rclk or negedge rrst_n)
    if (!rrst_n) rempty <= 1'b1;
    else         rempty <= rempty_val;

  assign rdata = mem[rbin[ADDR_W-1:0]];   // show-ahead: valid while !rempty
endmodule
