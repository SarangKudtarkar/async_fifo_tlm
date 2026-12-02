# Async FIFO: SystemC/TLM 2.0 performance model

A transaction-level model of a two-clock-domain FIFO. It answers architecture questions
(minimum depth, throughput, stalls for a given clock ratio and traffic) before or alongside RTL,
and serves as a reference model and a correlation target for the RTL/UVM bench.

## What is modelled
- Depth, strict FIFO order, full and empty as seen by each side.
- Pointer-synchronizer latency: a written word becomes readable after (sync + extra) read-clock periods;
  a freed slot becomes writable after (sync + extra) write-clock periods.
- Independent clock periods, steady / burst / random traffic.

## What is not modelled
Gray coding, metastability, MTBF, reset sequencing, timing closure. Those stay with RTL simulation, CDC checks, formal and STA.

## Build and run
    # SystemC installed?  Ubuntu:  sudo apt install libsystemc-dev   (SYSTEMC_HOME=/usr)
    # otherwise:  scripts/install_systemc.sh ~/systemc ; export SYSTEMC_HOME=~/systemc
    make            # builds build/fifo_tlm
    make run        # one scenario, writes results/trace.csv
    make plot       # occupancy-vs-time png
    make sweep      # min depth per scenario + throughput-vs-depth

Options of the binary: --depth --sync --extra --wr_period_ns --rd_period_ns --words
--pattern steady|burst|random --burst --gap --wr_prob --rd_prob --seed --trace

Output line: `METRICS depth=.. total_time_ns=.. throughput_mwps=.. max_occ=.. wr_stalls=.. rd_stalls=.. errors=..`

## Correlating with the RTL
Print the same METRICS line from the testbench at end of test. Occupancy = writes accepted minus reads done
(count it in a monitor); a write stall is a cycle where a write was requested while full is high.

    $display("METRICS depth=%0d words=%0d total_time_ns=%0.1f throughput_mwps=%0.4f max_occ=%0d wr_stalls=%0d rd_stalls=%0d",
             DEPTH, N, $realtime/1ns, N/($realtime/1000.0), max_occ, wr_stalls, rd_stalls);

Then:  `python3 scripts/correlate.py rtl_metrics.txt model_metrics.txt`

If numbers differ by more than 10 percent, adjust `--extra` (and `--sync`) until the model matches, and record the change.
That tuned model can then be reused for depth/clock-ratio what-if studies without re-running RTL.

## Where it sits in the flow
Architecture exploration (depth, clock ratio) -> RTL design (model as executable spec) ->
verification (scoreboard reference, performance correlation). It is not part of synthesis, place and route, or signoff.

## RTL + co-simulation
`rtl/async_fifo.sv` is a small gray-code async FIFO (depth 8). `tb/tb_top.sv` drives it with the same burst
traffic as the model and calls the TLM model core through DPI-C (`dpi/dpi_tlm.cpp`) as the reference:
every accepted read is compared with the model's data. The testbench also writes `results/rtl_metrics.txt`.

    make cosim       # Xcelium run, prints TEST PASSED/FAILED and a METRICS line
    make correlate   # runs the SystemC model with the same scenario and compares METRICS
    make check       # both

The SystemC kernel is not running inside Xcelium. The same `FifoCore` class is used in both places, with time
passed in from `$realtime` for the co-simulation and from the SystemC kernel for the standalone model.
