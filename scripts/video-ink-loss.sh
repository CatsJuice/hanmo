#!/bin/zsh
# Lists the frames of a screen recording in which many pixels got much lighter than in the frame
# before: ink that seems to vanish. Frames are decoded one after another, never sought to.
#
#   scripts/video-ink-loss.sh <video> [min-pixels] [crop]
#
# Do not judge a recording from `xcrun simctl io recordVideo` by frames pulled out with
# `ffmpeg -ss <t> -i …` (or an editor's seek): its keyframes carry a ~0.5 s composition offset,
# and a seek can land on a frame half a second old. A run of such frames looks exactly like the
# last strokes being undone and written again. Decode sequentially, as this script does.
# crop: an ffmpeg crop of the 516×688 downscale; the default is the sheet on an iPad Pro 13" desk.
set -euo pipefail
if [[ $# -lt 1 ]]; then
  echo "usage: $0 <video> [min-pixels] [crop]" >&2
  exit 1
fi
out=$(mktemp)
trap 'rm -f "$out"' EXIT
crop=${3:-480:480:18:105}
ffmpeg -v error -i "$1" -vf "format=gray,scale=516:688,crop=$crop,tblend=all_mode=subtract,lut=y='if(gt(val,40),255,0)',signalstats,metadata=print:key=lavfi.signalstats.YAVG:file=$out" -f null -
w=${crop%%:*} rest=${crop#*:} h=${rest%%:*}
awk -v m=${2:-12} -v n=$((w * h)) '/pts_time/ {split($0, a, "pts_time:"); t = a[2]} /YAVG/ {split($0, b, "="); c = b[2] / 255 * n; if (c >= m) printf "t=%s lighterPx=%d\n", t, c}' "$out"
