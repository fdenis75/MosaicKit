#!/bin/zsh
# Usage: run_omnishotcut.sh <omnishotcut-cli> <model-dir> <units: ane|gpu|cpu|all> <video>...
# Prints one line per video, labelled by position (v1, v2...) so that no file name leaves the machine:
# label, wxh, duration s, wall s, user+sys s, peak RSS MB, peak footprint MB, segments, General (shot) segments.
cli=$1; model=$2; units=$3; shift 3
i=0
for f in "$@"; do
  i=$((i+1))
  dim=$(ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of csv=p=0:s=x "$f")
  dur=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$f")
  out=$(/usr/bin/time -l "$cli" --model "$model" --compute-units "$units" --json "$f" 2>&1)
  wall=$(print -r -- "$out" | awk '/ real /{print $1}')
  cpu=$(print -r -- "$out" | awk '/ real /{print $3+$5}')
  rss=$(print -r -- "$out" | awk '/maximum resident/{printf "%.0f",$1/1048576}')
  pf=$(print -r -- "$out" | awk '/peak memory footprint/{printf "%.0f",$1/1048576}')
  segs=$(print -r -- "$out" | grep -c '"start"')
  shots=$(print -r -- "$out" | grep -c '"kind" *: *"General"')
  echo "v$i $dim ${dur}s wall=${wall} cpu=${cpu} rss=${rss}MB peak=${pf}MB segments=$segs shots=$shots"
done
