#!/usr/bin/env python3
"""Builds a 1080p clip with known transitions from N source clips and prints the ground truth as JSON.
Usage: make_synthetic.py OUT.mp4 CLIP1 CLIP2 ... CLIP8   (8 clips, 7 joins; file names are never printed)
Each clip contributes 6 s starting at 10 s. 'cut' joins are a 1-frame xfade (the filter needs a duration)."""
import json, subprocess, sys
out, clips = sys.argv[1], sys.argv[2:]
joins = [("cut", 0.034), ("cut", 0.034), ("fade", 1.0), ("fadeblack", 1.0), ("cut", 0.034), ("wipeleft", 0.5), ("fade", 2.0)]
assert len(clips) == len(joins) + 1
L = 6.0
args, filt = [], []
for i, c in enumerate(clips):
    args += ["-ss", "10", "-t", str(L), "-i", c]
    filt.append(f"[{i}:v]scale=1920:1080:force_original_aspect_ratio=increase,crop=1920:1080,fps=30,format=yuv420p,setsar=1[v{i}]")
truth, cur, acc = [], "v0", L
for k, (kind, d) in enumerate(joins):
    off = acc - d
    truth.append({"kind": kind, "start": round(off, 3), "end": round(off + d, 3)})
    nxt = f"x{k}"
    filt.append(f"[{cur}][v{k+1}]xfade=transition={kind if kind!='cut' else 'fade'}:duration={d}:offset={off}[{nxt}]")
    cur, acc = nxt, off + L
subprocess.run(["ffmpeg", "-v", "error", "-y", *args, "-filter_complex", ";".join(filt), "-map", f"[{cur}]",
                "-c:v", "libx264", "-crf", "20", "-pix_fmt", "yuv420p", out], check=True)
print(json.dumps({"duration": round(acc, 3), "transitions": truth}))
