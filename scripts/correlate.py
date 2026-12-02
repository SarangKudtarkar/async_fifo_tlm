#!/usr/bin/env python3
"""Compare RTL metrics with the TLM model. Usage: correlate.py rtl_metrics.txt model_metrics.txt
Each file must hold a line starting with METRICS followed by key=value pairs (last such line is used)."""
import sys

KEYS = ["total_time_ns", "throughput_mwps", "max_occ", "wr_stalls", "rd_stalls"]
TOL = 10.0  # percent

def load(path):
    last = None
    for line in open(path):
        if line.startswith("METRICS"):
            last = line
    if last is None:
        sys.exit(f"no METRICS line in {path}")
    return dict(kv.split("=") for kv in last.split()[1:])

def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    rtl, tlm = load(sys.argv[1]), load(sys.argv[2])
    print(f"{'metric':18s} {'RTL':>12s} {'TLM':>12s} {'diff %':>8s}")
    bad = False
    for k in KEYS:
        if k not in rtl or k not in tlm:
            continue
        a, b = float(rtl[k]), float(tlm[k])
        diff = 0.0 if a == b else (abs(b - a) / max(abs(a), 1e-9) * 100.0)
        flag = "" if diff <= TOL else "  <-- tune"
        bad |= diff > TOL
        print(f"{k:18s} {a:12.3f} {b:12.3f} {diff:8.1f}{flag}")
    print("\nIf the numbers disagree, adjust --extra (and --sync if your RTL uses another synchronizer length) and re-run.")
    sys.exit(1 if bad else 0)

if __name__ == "__main__":
    main()
