#!/usr/bin/env python3
"""Reads native_probe CSV and prints candidate cut/transition times using simple rules.
Usage: analyse_signals.py signals.csv"""
import csv, sys
rows = list(csv.DictReader(open(sys.argv[1])))
t = [float(r["t"]) for r in rows]; mad = [float(r["mad"]) for r in rows]
lag = [float(r["lag"]) for r in rows]; hist = [float(r["hist"]) for r in rows]
def peaks(sig, thr, gap=0.5, ratio=None):
    out = []
    for i, v in enumerate(sig):
        if v < thr: continue
        lo = max(0, i - 15); hi = min(len(sig), i + 16)
        if v < max(sig[lo:hi]): continue          # local max in +-0.5 s
        if ratio:                                 # adaptive: v / mean of the neighbours (excluding +-2) 
            nb = sig[lo:i-2] + sig[i+3:hi]
            if nb and v < ratio * (sum(nb) / len(nb)) : continue
        if not out or t[i] - out[-1] > gap: out.append(round(t[i], 2))
    return out
print("mad  >12      :", peaks(mad, 12))
print("mad  >12 adapt:", peaks(mad, 8, ratio=3.0))
print("hist >0.25    :", peaks(hist, 0.25))
print("hist >0.15 ad.:", peaks(hist, 0.1, ratio=3.0))
print("lag  >20      :", peaks(lag, 20, gap=1.0))
for name, s in (("mad", mad), ("hist", hist), ("lag", lag)):
    print(name, "top:", [(round(s[i], 3), round(t[i], 2)) for i in sorted(range(len(s)), key=lambda k: -s[k])[:10]])
