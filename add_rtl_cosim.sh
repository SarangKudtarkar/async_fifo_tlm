#!/bin/bash
# add_rtl_cosim.sh - run from inside async_fifo_tlm/
set -e
[ -f src/fifo_tlm.h ] || { echo "run this from the async_fifo_tlm directory"; exit 1; }
mkdir -p rtl tb dpi results build

# ------------------------------------------------------------ src/fifo_core.h (shared model core, no SystemC)
cat > src/fifo_core.h << 'EOF_CORE'
#pragma once
#include <cstdint>
#include <deque>

// Pure C++ core of the async FIFO TLM model. Times are in ns and are passed in by the caller
// (SystemC kernel time in the TLM model, $realtime in the DPI-C co-simulation).
struct FifoCore {
  struct Entry { uint32_t data; double visible_at; };
  unsigned depth;
  double wr_to_rd, rd_to_wr;
  std::deque<Entry>  q;        // words written and not yet read (true occupancy)
  std::deque<double> free_at;  // when each freed slot becomes visible to the writer
  unsigned max_occ = 0;

  FifoCore(unsigned d, double wr_ns, double rd_ns, unsigned sync, unsigned extra)
    : depth(d), wr_to_rd(rd_ns * (sync + extra)), rd_to_wr(wr_ns * (sync + extra)) {}

  void purge(double now) {
    while (!free_at.empty() && free_at.front() <= now + 1e-6) free_at.pop_front();
  }
  void note_occ() { if (q.size() > max_occ) max_occ = (unsigned)q.size(); }

  // Strict (used by the SystemC model): refuses when full.
  bool try_write(uint32_t v, double now) {
    purge(now);
    if (q.size() + free_at.size() >= depth) return false;
    q.push_back({v, now + wr_to_rd});
    note_occ();
    return true;
  }
  // Strict: refuses when empty or when the newest word is not yet visible.
  bool try_read(uint32_t& v, double now) {
    if (q.empty() || q.front().visible_at > now + 1e-6) return false;
    v = q.front().data; q.pop_front();
    free_at.push_back(now + rd_to_wr);
    return true;
  }
  // Reference mode (used by co-simulation): always follows the RTL, reports disagreements.
  // returns 0 = model also considered the FIFO not full, 1 = model thought it was full
  int push_any(uint32_t v, double now) {
    purge(now);
    int full = (q.size() + free_at.size() >= depth) ? 1 : 0;
    q.push_back({v, now + wr_to_rd});
    note_occ();
    return full;
  }
  // returns 0 = ok, 1 = data present but model thought it was not visible yet, 2 = model empty
  int pop_any(uint32_t& v, double now) {
    if (q.empty()) return 2;
    int rc = (q.front().visible_at <= now + 1e-6) ? 0 : 1;
    v = q.front().data; q.pop_front();
    free_at.push_back(now + rd_to_wr);
    return rc;
  }
};
EOF_CORE

# ------------------------------------------------------------ patch src/fifo_tlm.h to use FifoCore
python3 - << 'EOF_PY'
p = "src/fifo_tlm.h"
s = open(p).read()
if "fifo_core.h" in s:
    print("fifo_tlm.h already patched")
else:
    s = s.replace("#include <fstream>\n", "#include <fstream>\n#include \"fifo_core.h\"\n", 1)
    start = s.index("struct AsyncFifoTLM : sc_module {")
    w = s.index("// Writer: its own clock period")
    end = s.rfind("// ------", 0, w)
    new = r'''struct AsyncFifoTLM : sc_module {
  tlm_utils::simple_target_socket<AsyncFifoTLM> wr_sock;
  tlm_utils::simple_target_socket<AsyncFifoTLM> rd_sock;

  AsyncFifoTLM(sc_module_name n, const Cfg& c, Stats& s, std::ofstream* tr)
    : sc_module(n), wr_sock("wr_sock"), rd_sock("rd_sock"),
      core_(c.depth, c.wr_period_ns, c.rd_period_ns, c.sync_stages, c.extra_cycles),
      stats_(s), trace_(tr)
  {
    wr_sock.register_b_transport(this, &AsyncFifoTLM::write_t);
    rd_sock.register_b_transport(this, &AsyncFifoTLM::read_t);
  }

private:
  FifoCore core_;
  Stats& stats_;
  std::ofstream* trace_;

  static double ns(const sc_time& t) { return t.to_seconds() * 1e9; }

  void log(double now_ns) {
    stats_.max_occ = core_.max_occ;
    if (trace_) *trace_ << now_ns << "," << core_.q.size() << "\n";
  }

  void write_t(tlm::tlm_generic_payload& p, sc_time& d) {
    double now = ns(sc_time_stamp() + d);
    uint32_t v; std::memcpy(&v, p.get_data_ptr(), 4);
    if (!core_.try_write(v, now)) { p.set_response_status(tlm::TLM_GENERIC_ERROR_RESPONSE); return; }
    p.set_response_status(tlm::TLM_OK_RESPONSE);
    log(now);
  }

  void read_t(tlm::tlm_generic_payload& p, sc_time& d) {
    double now = ns(sc_time_stamp() + d);
    uint32_t v = 0;
    if (!core_.try_read(v, now)) { p.set_response_status(tlm::TLM_GENERIC_ERROR_RESPONSE); return; }
    std::memcpy(p.get_data_ptr(), &v, 4);
    p.set_response_status(tlm::TLM_OK_RESPONSE);
    log(now);
  }
};

'''
    s = s[:start] + new + s[end:]
    open(p, "w").write(s)
    print("patched fifo_tlm.h")
EOF_PY

# ------------------------------------------------------------ dpi/dpi_tlm.cpp
cat > dpi/dpi_tlm.cpp << 'EOF_DPI'
// DPI-C bridge: the SystemVerilog testbench calls the TLM model core as its reference model.
#include "fifo_core.h"

static FifoCore* g_core = nullptr;

extern "C" {

void tlm_init(int depth, double wr_ns, double rd_ns, int sync_stages, int extra) {
  delete g_core;
  g_core = new FifoCore((unsigned)depth, wr_ns, rd_ns, (unsigned)sync_stages, (unsigned)extra);
}

// 0 = ok, 1 = model thought the FIFO was full
int tlm_write(unsigned int data, double now_ns) { return g_core->push_any(data, now_ns); }

// 0 = ok, 1 = data present but not yet visible in the model, 2 = model empty
int tlm_read(unsigned int* data, double now_ns) {
  uint32_t v = 0;
  int rc = g_core->pop_any(v, now_ns);
  *data = v;
  return rc;
}

int tlm_max_occ() { return (int)g_core->max_occ; }

}
EOF_DPI

# ------------------------------------------------------------ rtl/async_fifo.sv
cat > rtl/async_fifo.sv << 'EOF_RTL'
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
EOF_RTL

# ------------------------------------------------------------ tb/tb_top.sv
cat > tb/tb_top.sv << 'EOF_TB'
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
EOF_TB

# ------------------------------------------------------------ Makefile targets (appended once)
if ! grep -q "^cosim:" Makefile; then
cat >> Makefile << 'EOF_MK2'

build/libdpi_tlm.so: dpi/dpi_tlm.cpp src/fifo_core.h
> mkdir -p build
> $(CXX) -std=c++14 -O2 -fPIC -shared -Isrc dpi/dpi_tlm.cpp -o $@

cosim: build/libdpi_tlm.so
> mkdir -p results
> xrun -sv -64bit -top tb_top -sv_lib $(CURDIR)/build/libdpi_tlm rtl/async_fifo.sv tb/tb_top.sv +words=2000 +wr_ns=10 +rd_ns=25 +burst=8 +gap=24

correlate: $(BIN)
> ./$(BIN) --wr_period_ns 10 --rd_period_ns 25 --pattern burst --burst 8 --gap 24 --depth 8 --words 2000 | grep METRICS > results/model_metrics.txt
> python3 scripts/correlate.py results/rtl_metrics.txt results/model_metrics.txt

check: cosim correlate
EOF_MK2
fi

cat >> README.md << 'EOF_RD2'

## RTL + co-simulation
`rtl/async_fifo.sv` is a small gray-code async FIFO (depth 8). `tb/tb_top.sv` drives it with the same burst
traffic as the model and calls the TLM model core through DPI-C (`dpi/dpi_tlm.cpp`) as the reference:
every accepted read is compared with the model's data. The testbench also writes `results/rtl_metrics.txt`.

    make cosim       # Xcelium run, prints TEST PASSED/FAILED and a METRICS line
    make correlate   # runs the SystemC model with the same scenario and compares METRICS
    make check       # both

The SystemC kernel is not running inside Xcelium. The same `FifoCore` class is used in both places, with time
passed in from `$realtime` for the co-simulation and from the SystemC kernel for the standalone model.
EOF_RD2

echo "Done. Next:  make cosim && make correlate"
