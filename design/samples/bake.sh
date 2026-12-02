#!/bin/zsh
# Bakes the sample works on a simulator. Usage: bake.sh <data dir> <work dir> [slugs]
# <data dir> holds hanzi/graphics.txt and kanjivg/*.svg (see README.md).
set -e
cd "$(dirname "$0")/../../apps/ios"
DATA=$1 WORK=$2 ONLY=${3:-}
PICK=() BAKE=()
if [[ -n $ONLY ]]; then PICK=(--only $ONLY); BAKE=(-bakeOnly $ONLY); fi
SIM=${SIM:-"iPad Air 11-inch (M4)"}
python3 ../../design/samples/make_scripts.py --hanzi $DATA/hanzi/graphics.txt --kanjivg $DATA/kanjivg --out $WORK/scripts $PICK
xcodebuild -project Hanmo.xcodeproj -scheme Hanmo -configuration Debug -destination "platform=iOS Simulator,name=$SIM" \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO build -quiet
xcrun simctl boot "$SIM" 2>/dev/null || true
xcrun simctl install "$SIM" build/Build/Products/Debug-iphonesimulator/Hanmo.app
mkdir -p $WORK/baked
xcrun simctl launch --console-pty "$SIM" so.oooo.hanmo -bakeSamples $WORK/scripts $WORK/baked $BAKE 2>&1 | grep '\[bake\]'
