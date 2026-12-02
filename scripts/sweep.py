#!/usr/bin/env python3
"""Parameter sweeps: minimum depth per scenario, and throughput versus depth."""
import csv, os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
BIN = os.path.join(HERE, "..", "build", "fifo_tlm")
RES = os.path.join(HERE, "..", "results")
os.makedirs(RES, exist_ok=True)

def run(args):
    r = subprocess.run([BIN] + [str(a) for a in args], capture_output=True, text=True)
    for line in r.stdout.splitlines():
        if line.startswith("METRICS"):
            return dict(kv.split("=") for kv in line.split()[1:])
    raise RuntimeError("no METRICS line:\n" + r.stdout + r.stderr)

SCENARIOS = [
    dict(name="wr fast, rd slow, bursty",  wr=10, rd=25, pat="burst", burst=8,  gap=24),
    dict(name="equal clocks, bursty",      wr=10, rd=10, pat="burst", burst=16, gap=16),
    dict(name="wr slow, rd fast, steady",  wr=25, rd=10, pat="steady", burst=0, gap=0),
    dict(name="equal clocks, steady",      wr=10, rd=10, pat="steady", burst=0, gap=0),
    dict(name="wr fast, rd slow, steady",  wr=10, rd=25, pat="steady", burst=0, gap=0),
]
WORDS = 5000

def args_for(s, depth):
    a = ["--depth", depth, "--wr_period_ns", s["wr"], "--rd_period_ns", s["rd"],
         "--pattern", s["pat"], "--words", WORDS]
    if s["pat"] == "burst":
        a += ["--burst", s["burst"], "--gap", s["gap"]]
    return a

def min_depth(s):
    for d in range(1, 257):
        m = run(args_for(s, d))
        if m["wr_stalls"] == "0" and m["errors"] == "0" and m["timeout"] == "0":
            return d, m
    return None, None

def main():
    if not os.path.exists(BIN):
        sys.exit("build first:  make")
    rows = []
    print(f"{'scenario':32s} {'min depth (0 write stalls)':>26s}")
    for s in SCENARIOS:
        d, m = min_depth(s)
        rows.append([s["name"], s["wr"], s["rd"], s["pat"], d if d else "none"])
        print(f"{s['name']:32s} {str(d) if d else 'none (write rate > read rate)':>26s}")
    with open(os.path.join(RES, "min_depth.csv"), "w", newline="") as f:
        w = csv.writer(f); w.writerow(["scenario", "wr_ns", "rd_ns", "pattern", "min_depth"]); w.writerows(rows)

    s = SCENARIOS[3]
    pts = []
    for d in range(1, 17):
        m = run(args_for(s, d))
        pts.append((d, float(m["throughput_mwps"]), int(m["wr_stalls"])))
    with open(os.path.join(RES, "depth_vs_throughput.csv"), "w", newline="") as f:
        w = csv.writer(f); w.writerow(["depth", "throughput_mwps", "wr_stalls"]); w.writerows(pts)
    print("\nthroughput vs depth (equal clocks, steady):")
    for d, t, st in pts:
        print(f"  depth {d:2d}: {t:7.3f} Mwords/s, write stalls {st}")
    try:
        import matplotlib; matplotlib.use("Agg")
        import matplotlib.pyplot as plt
        plt.plot([p[0] for p in pts], [p[1] for p in pts], marker="o")
        plt.xlabel("FIFO depth"); plt.ylabel("throughput (Mwords/s)")
        plt.title("Throughput vs depth, equal clocks"); plt.grid(True)
        plt.savefig(os.path.join(RES, "depth_vs_throughput.png"), dpi=150)
    except ImportError:
        print("(matplotlib not installed, skipped plot)")

if __name__ == "__main__":
    main()
