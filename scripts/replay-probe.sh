#!/bin/zsh
# Plays a work's replay on an iOS simulator again and again and checks every frame for ink that
# goes missing (see ReplayProbe.swift). Exits 0 when no frame lost ink.
#
#   scripts/replay-probe.sh <simulator-udid> <work-id> [loops] [speed] [jitter] [seed]
#
# jitter: random (seeded frame times with the odd long stall, the default), real or steady.
# The Debug app must be installed on the simulator, and the samples baked (open the app once).
# Sample ids: 887FF42D-D6FC-5604-8092-20069CAEDFFD 永, CE81D6A5-E052-577E-8123-19EDF57B243F 福,
# D1AF1D49-E593-571D-86FB-14B45FA32A53 千字文.
set -e
udid=$1 work=$2
loops=${3:-3} speed=${4:-1} jitter=${5:-random} seed=${6:-1}
xcrun simctl launch --console-pty --terminate-running-process "$udid" so.oooo.hanmo \
  -openDesk -shotWork "$work" -shotReplay YES \
  -replayProbe "$loops" -replayProbeSpeed "$speed" -replayProbeJitter "$jitter" -replayProbeSeed "$seed" 2>&1 \
  | grep --line-buffered REPLAYPROBE | tee /dev/stderr | grep -q "REPLAYPROBE RESULT.* PASS"
