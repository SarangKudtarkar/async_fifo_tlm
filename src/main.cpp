#include "fifo_tlm.h"
#include <iostream>
#include <cstdio>
#include <cstdlib>

static void parse(int argc, char* argv[], Cfg& c) {
  for (int i = 1; i < argc; ++i) {
    std::string k = argv[i];
    auto next = [&]() -> std::string {
      if (i + 1 >= argc) { std::cerr << "missing value for " << k << "\n"; std::exit(2); }
      return std::string(argv[++i]);
    };
    if      (k == "--depth")        c.depth        = std::stoul(next());
    else if (k == "--sync")         c.sync_stages  = std::stoul(next());
    else if (k == "--extra")        c.extra_cycles = std::stoul(next());
    else if (k == "--wr_period_ns") c.wr_period_ns = std::stod(next());
    else if (k == "--rd_period_ns") c.rd_period_ns = std::stod(next());
    else if (k == "--words")        c.words        = std::stoul(next());
    else if (k == "--pattern")      c.pattern      = next();
    else if (k == "--burst")        c.burst        = std::stoul(next());
    else if (k == "--gap")          c.gap          = std::stoul(next());
    else if (k == "--wr_prob")      c.wr_prob      = std::stod(next());
    else if (k == "--rd_prob")      c.rd_prob      = std::stod(next());
    else if (k == "--seed")         c.seed         = std::stoul(next());
    else if (k == "--timeout_us")   c.timeout_us   = std::stod(next());
    else if (k == "--trace")        c.trace        = next();
    else { std::cerr << "unknown option " << k << "\n"; std::exit(2); }
  }
  if (c.depth < 1) { std::cerr << "depth must be >= 1\n"; std::exit(2); }
}

int sc_main(int argc, char* argv[]) {
  Cfg cfg; Stats st;
  parse(argc, argv, cfg);

  std::ofstream trace;
  if (!cfg.trace.empty()) { trace.open(cfg.trace); trace << "time_ns,occupancy\n"; }

  AsyncFifoTLM fifo("fifo", cfg, st, cfg.trace.empty() ? nullptr : &trace);
  Writer wr("writer", cfg, st);
  Reader rd("reader", cfg, st);
  wr.sock.bind(fifo.wr_sock);
  rd.sock.bind(fifo.rd_sock);

  sc_start(cfg.timeout_us, SC_US);

  double total_ns = st.done ? st.rd_done_ns : 0.0;
  double mwps = (st.done && total_ns > 0) ? double(cfg.words) / (total_ns / 1000.0) : 0.0;
  std::printf("METRICS depth=%u wr_period_ns=%.3f rd_period_ns=%.3f words=%u total_time_ns=%.1f "
              "throughput_mwps=%.4f max_occ=%u wr_stalls=%llu rd_stalls=%llu errors=%llu timeout=%d\n",
              cfg.depth, cfg.wr_period_ns, cfg.rd_period_ns, cfg.words, total_ns, mwps,
              st.max_occ, (unsigned long long)st.wr_stalls, (unsigned long long)st.rd_stalls,
              (unsigned long long)st.errors, st.done ? 0 : 1);
  return (st.errors == 0 && st.done) ? 0 : 1;
}
