`timescale 1ns/1ps
module tb_top;
  localparam int DATA_W = 32;
  localparam int ADDR_W = 3;
  localparam int DEPTH  = 1 << ADDR_W;

  import "DPI-C" function void tlm_init(input int depth, input real wr_ns, input real rd_ns,
                                        input int sync_stages, input int extra);
  import "DPI-C" function int  tlm_write(input int unsigned data, input real now_ns);
  import "DPI-C" function int  tlm_read(output int unsigned data, input real now_ns);
  import "DPI-C" function int  tlm_max_occ();

  logic              wclk, rclk, wrst_n, rrst_n, winc, rinc, wfull, rempty;
  logic [DATA_W-1:0] wdata, rdata;

  async_fifo #(.DATA_W(DATA_W), .ADDR_W(ADDR_W)) dut (.*);

  real WR_NS, RD_NS;
  int  WORDS, BURST, GAP, SYNC, EXTRA;
  real t0, rd_done;

  function automatic logic [31:0] word_of(input int unsigned i);
    return i * 32'd2654435761 + 32'd12345;
  endfunction

  // ---------------- configuration, clocks, reset
  initial begin
    if (!$value$plusargs("wr_ns=%f", WR_NS))   WR_NS = 10.0;
    if (!$value$plusargs("rd_ns=%f", RD_NS))   RD_NS = 25.0;
    if (!$value$plusargs("words=%d", WORDS))   WORDS = 2000;
    if (!$value$plusargs("burst=%d", BURST))   BURST = 8;
    if (!$value$plusargs("gap=%d",   GAP))     GAP   = 24;
    if (!$value$plusargs("sync=%d",  SYNC))    SYNC  = 2;
    if (!$value$plusargs("extra=%d", EXTRA))   EXTRA = 1;
    tlm_init(DEPTH, WR_NS, RD_NS, SYNC, EXTRA);

    wclk = 0; rclk = 0; wrst_n = 0; rrst_n = 0; winc = 0; rinc = 0; wdata = '0;
    fork
      forever #(WR_NS/2.0) wclk = ~wclk;
      forever #(RD_NS/2.0) rclk = ~rclk;
    join_none

    fork
      begin repeat (5) @(negedge wclk); wrst_n = 1; end
      begin repeat (2) @(negedge rclk); rrst_n = 1; end
    join
    t0 = $realtime;

    #(real'(WORDS) * (WR_NS + RD_NS) * 40.0 + 100000.0);
    $display("TEST FAILED (timeout)");
    $finish;
  end

  // ---------------- write side: monitor what the DUT accepted, then drive the next request
  int sent, in_burst, idle, wr_cnt, rd_cnt, occ, max_occ;
  int wr_stalls, rd_stalls, got;
  int data_errors, tlm_data_mismatch, tlm_empty_mismatch, tlm_full_mismatch, tlm_not_visible;

  always @(posedge wclk or negedge wrst_n) begin
    if (!wrst_n) begin
      winc <= 1'b0; wdata <= '0;
      sent = 0; in_burst = 0; idle = 0; wr_cnt = 0; wr_stalls = 0; max_occ = 0; tlm_full_mismatch = 0;
    end else begin
      if (winc) begin
        if (!wfull) begin                               // accepted at this edge
          if (tlm_write(wdata, $realtime) != 0) tlm_full_mismatch++;
          wr_cnt++; sent++; in_burst++;
          occ = wr_cnt - rd_cnt;                        // can be off by one on a coincident read edge
          if (occ > max_occ) max_occ = occ;
          if (GAP > 0 && in_burst >= BURST) begin in_burst = 0; idle = GAP; end
        end else begin
          wr_stalls++;                                  // requested while full
        end
      end
      if (winc && wfull)      begin end                 // hold the same request
      else if (sent >= WORDS) winc <= 1'b0;
      else if (idle > 0)      begin winc <= 1'b0; idle = idle - 1; end
      else                    begin winc <= 1'b1; wdata <= word_of(sent); end
    end
  end

  // ---------------- read side: reads whenever it can, TLM model is the reference
  int unsigned exp_tlm;
  int rc;

  always @(posedge rclk or negedge rrst_n) begin
    if (!rrst_n) begin
      rinc <= 1'b0; got = 0; rd_cnt = 0; rd_stalls = 0;
      data_errors = 0; tlm_data_mismatch = 0; tlm_empty_mismatch = 0; tlm_not_visible = 0;
    end else begin
      if (rinc) begin
        if (!rempty) begin                              // read accepted at this edge
          rc = tlm_read(exp_tlm, $realtime);
          if (rc == 2) tlm_empty_mismatch++;
          else begin
            if (rc == 1) tlm_not_visible++;
            if (rdata !== exp_tlm) begin
              tlm_data_mismatch++;
              if (tlm_data_mismatch < 5) $display("%0t: TLM mismatch rdata=%h tlm=%h", $time, rdata, exp_tlm);
            end
          end
          if (rdata !== word_of(got)) begin
            data_errors++;
            if (data_errors < 5) $display("%0t: DATA error idx=%0d rdata=%h exp=%h", $time, got, rdata, word_of(got));
          end
          got++; rd_cnt++;
          if (got == WORDS) begin rd_done = $realtime; report(); $finish; end
        end else begin
          rd_stalls++;
        end
      end
      rinc <= (got < WORDS);
    end
  end

  // ---------------- report
  task automatic report();
    real total_ns, thr;
    int  errors, fd;
    string line;
    total_ns = rd_done - t0;
    thr      = real'(WORDS) / (total_ns / 1000.0);
    errors   = data_errors + tlm_data_mismatch + tlm_empty_mismatch;
    line = $sformatf("METRICS depth=%0d wr_period_ns=%0.3f rd_period_ns=%0.3f words=%0d total_time_ns=%0.1f throughput_mwps=%0.4f max_occ=%0d wr_stalls=%0d rd_stalls=%0d errors=%0d",
                     DEPTH, WR_NS, RD_NS, WORDS, total_ns, thr, max_occ, wr_stalls, rd_stalls, errors);
    $display("%s", line);
    $display("INFO tlm_max_occ=%0d tlm_said_full_but_rtl_accepted=%0d tlm_said_not_yet_visible=%0d",
             tlm_max_occ(), tlm_full_mismatch, tlm_not_visible);
    fd = $fopen("results/rtl_metrics.txt", "w");
    $fdisplay(fd, "%s", line);
    $fclose(fd);
    if (errors == 0) $display("TEST PASSED");
    else             $display("TEST FAILED (data_errors=%0d tlm_data=%0d tlm_empty=%0d)", data_errors, tlm_data_mismatch, tlm_empty_mismatch);
  endtask
endmodule
