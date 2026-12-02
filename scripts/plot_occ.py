#!/usr/bin/env python3
import csv, sys
path = sys.argv[1] if len(sys.argv) > 1 else "results/trace.csv"
t, o = [], []
with open(path) as f:
    for r in csv.DictReader(f):
        t.append(float(r["time_ns"])); o.append(int(r["occupancy"]))
try:
    import matplotlib; matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    plt.step(t, o, where="post")
    plt.xlabel("time (ns)"); plt.ylabel("occupancy (words)"); plt.title("FIFO occupancy over time"); plt.grid(True)
    out = path.replace(".csv", ".png")
    plt.savefig(out, dpi=150); print("wrote", out)
except ImportError:
    print("matplotlib not installed; max occupancy =", max(o))
