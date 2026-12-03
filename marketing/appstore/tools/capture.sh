#!/bin/zsh
# Captures the raw screens for the store screenshots.
# usage: capture.sh <target> <lang,...|all>
#   targets: iphone ipad duo-inner duo-upright duo-outer
# Simulators are picked by name (HM-Shots-<device type>), so a person's own simulators are never used.
# The iPhone Duo's inner display only lights up once the simulator is unfolded (Claude's simulator
# tool: set_posture open); a closed one shows the outer display. Capture each posture for every
# language in one go.
# Output: marketing/appstore/build/raw/<lang>/<target>/<scene>.png
set -e
here=${0:A:h}
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode-27.2.0.app/Contents/Developer}
target=$1 langs=${2:-all}
[[ $langs == all ]] && langs=en,zh-Hans,zh-Hant,ja,ko,de,fr,es,it,nl,pl,pt-BR,ru,uk,tr,th,vi,id,hi
shot=$here/sim-shot.sh

# The sample works that come with the app.
bamboo=8277A224-0781-593A-B0E6-B6286F5C8119 fu=CE81D6A5-E052-577E-8123-19EDF57B243F
jingyesi=E7EE8BD5-42AC-555E-9444-F3D07614AF46 mountains=E7C4A3C0-C30B-5F5A-A5AC-C2F619AFF889
plum=0C2756D3-A1ED-5067-80A0-B1BC654633A3 qianziwen=D1AF1D49-E593-571D-86FB-14B45FA32A53
yong=887FF42D-D6FC-5604-8092-20069CAEDFFD

udid() { xcrun simctl list devices available | grep "HM-Shots-$1 (" | head -1 | grep -o -E '[0-9A-F-]{36}'; }
desk() { echo -openDesk -shotWork $1 ${2:+-shotPanel $2}; }

case $target in
  iphone) id=$(udid iPhone-17-Pro-Max) display=- ;;
  ipad) id=$(udid iPad-Pro-13-inch-M5-12GB) display=- ;;
  duo-inner) id=$(udid iPhone-Duo) display=primary-1 ;;
  duo-outer) id=$(udid iPhone-Duo) display=primary ;;
  # The open iPhone Duo stood upright: turn the simulator to portrait first (no command line switch).
  duo-upright) id=$(udid iPhone-Duo) display=primary-1 ;;
esac
xcrun simctl boot $id 2>/dev/null || true
xcrun simctl bootstatus $id -b >/dev/null
xcrun simctl ui $id appearance light

for lang in ${(s:,:)langs}; do
  dir=$here/../build/raw/$lang/$target
  mkdir -p $dir
  s() { local scene=$1 wait=$2; shift 2; $shot $id $lang $dir/$scene.png $display $wait "$@" >/dev/null; }
  case $target in
    iphone|ipad)
      s gallery 7
      s desk 7 ${=$(desk $jingyesi)}
      s ink 7 ${=$(desk $bamboo ink)}
      s paper 7 ${=$(desk $fu paper)}
      s replay 45 ${=$(desk $jingyesi)} -shotReplay YES
      s surface 7 ${=$(desk $yong desk)}
      s brush 7 ${=$(desk $qianziwen brush)}
      s share 7 ${=$(desk $plum share)}
      ;;
    duo-inner)
      s gallery 7
      s desk 7 ${=$(desk $plum)}
      s replay 26 ${=$(desk $mountains)} -shotReplay YES
      s paper 7 ${=$(desk $fu paper)}
      s surface 7 ${=$(desk $yong desk)}
      ;;
    duo-upright)
      s desk 7 ${=$(desk $jingyesi)}
      s ink 7 ${=$(desk $bamboo ink)}
      ;;
    duo-outer)
      s gallery 7
      s brush 7 ${=$(desk $qianziwen brush)}
      ;;
  esac
  echo $lang $target
done
