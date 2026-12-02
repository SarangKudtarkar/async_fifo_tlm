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
