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
