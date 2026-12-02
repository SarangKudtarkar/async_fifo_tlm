#pragma once
#include <systemc>
#include <tlm>
#include <tlm_utils/simple_target_socket.h>
#include <tlm_utils/simple_initiator_socket.h>
#include <deque>
#include <random>
#include <string>
#include <cstdint>
#include <cstring>
#include <fstream>
#include "fifo_core.h"

using namespace sc_core;

struct Cfg {
  unsigned depth        = 16;
  unsigned sync_stages  = 2;      // synchronizer flops in each pointer path
  unsigned extra_cycles = 1;      // pointer register + compare; main tuning knob for RTL correlation
  double   wr_period_ns = 10.0;
  double   rd_period_ns = 25.0;
  uint32_t words        = 10000;
  std::string pattern   = "steady";  // steady | burst | random   (writer side)
  unsigned burst        = 8;         // words per burst (burst pattern)
  unsigned gap          = 24;        // idle write cycles between bursts
  double   wr_prob      = 0.5;       // per-cycle write probability (random pattern)
  double   rd_prob      = 1.0;       // per-cycle read probability
  unsigned seed         = 1;
  double   timeout_us   = 100000.0;
  std::string trace;                 // optional occupancy trace csv
};

struct Stats {
  uint64_t wr_stalls = 0, rd_stalls = 0, errors = 0;
  double   wr_done_ns = 0, rd_done_ns = 0;
  unsigned max_occ = 0;
  bool     done = false;
};

static inline uint32_t word_of(uint32_t i) { return i * 2654435761u + 12345u; }

// ---------------------------------------------------------------------------
// FIFO model: two target sockets (write side, read side). Only user-visible
// behaviour is kept: order, depth, full/empty and pointer-synchronizer latency.
// ---------------------------------------------------------------------------
struct AsyncFifoTLM : sc_module {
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

// ---------------------------------------------------------------------------
// Writer: its own clock period, steady / burst / random traffic
// ---------------------------------------------------------------------------
struct Writer : sc_module {
  tlm_utils::simple_initiator_socket<Writer> sock;
  SC_HAS_PROCESS(Writer);
  Writer(sc_module_name n, const Cfg& c, Stats& s)
    : sc_module(n), sock("sock"), cfg(c), st(s) { SC_THREAD(run); }

  void run() {
    std::mt19937 rng(cfg.seed);
    std::uniform_real_distribution<double> u(0.0, 1.0);
    sc_time T(cfg.wr_period_ns, SC_NS);
    uint32_t sent = 0;
    unsigned in_burst = 0;
    while (sent < cfg.words) {
      bool attempt = true;
      if (cfg.pattern == "burst") {
        if (in_burst >= cfg.burst) { wait(T * double(cfg.gap)); in_burst = 0; }
      } else if (cfg.pattern == "random") {
        attempt = (u(rng) < cfg.wr_prob);
      }
      if (attempt) {
        uint32_t v = word_of(sent);
        tlm::tlm_generic_payload p;
        sc_time d = SC_ZERO_TIME;
        p.set_command(tlm::TLM_WRITE_COMMAND);
        p.set_address(0);
        p.set_data_ptr(reinterpret_cast<unsigned char*>(&v));
        p.set_data_length(4);
        p.set_streaming_width(4);
        p.set_byte_enable_ptr(nullptr);
        p.set_dmi_allowed(false);
        p.set_response_status(tlm::TLM_INCOMPLETE_RESPONSE);
        sock->b_transport(p, d);
        if (p.is_response_ok()) { ++sent; ++in_burst; } else { ++st.wr_stalls; }
      }
      wait(T);
    }
    st.wr_done_ns = sc_time_stamp().to_seconds() * 1e9;
  }
  const Cfg& cfg; Stats& st;
};

// ---------------------------------------------------------------------------
// Reader: own clock, checks ordering/data, stops the simulation when done
// ---------------------------------------------------------------------------
struct Reader : sc_module {
  tlm_utils::simple_initiator_socket<Reader> sock;
  SC_HAS_PROCESS(Reader);
  Reader(sc_module_name n, const Cfg& c, Stats& s)
    : sc_module(n), sock("sock"), cfg(c), st(s) { SC_THREAD(run); }

  void run() {
    std::mt19937 rng(cfg.seed + 1000);
    std::uniform_real_distribution<double> u(0.0, 1.0);
    sc_time T(cfg.rd_period_ns, SC_NS);
    uint32_t got = 0;
    while (got < cfg.words) {
      if (cfg.rd_prob >= 1.0 || u(rng) < cfg.rd_prob) {
        uint32_t v = 0;
        tlm::tlm_generic_payload p;
        sc_time d = SC_ZERO_TIME;
        p.set_command(tlm::TLM_READ_COMMAND);
        p.set_address(0);
        p.set_data_ptr(reinterpret_cast<unsigned char*>(&v));
        p.set_data_length(4);
        p.set_streaming_width(4);
        p.set_byte_enable_ptr(nullptr);
        p.set_dmi_allowed(false);
        p.set_response_status(tlm::TLM_INCOMPLETE_RESPONSE);
        sock->b_transport(p, d);
        if (p.is_response_ok()) {
          if (v != word_of(got)) ++st.errors;
          ++got;
        } else {
          ++st.rd_stalls;
        }
      }
      wait(T);
    }
    st.rd_done_ns = sc_time_stamp().to_seconds() * 1e9;
    st.done = true;
    sc_stop();
  }
  const Cfg& cfg; Stats& st;
};
