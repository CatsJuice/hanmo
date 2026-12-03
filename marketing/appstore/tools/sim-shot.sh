#!/bin/zsh
# Launches Hanmo in a simulator in one language and takes one screenshot.
# usage: sim-shot.sh <udid> <lang> <out.png> <display|-> <wait> [launch args...]
# The launch args are the Debug-only screenshot switches: -openDesk -shotWork <id>,
# -shotPanel <brush|ink|paper|desk|pen|share|copybook>, -shotReplay YES.
set -e
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode-27.2.0.app/Contents/Developer}
udid=$1 lang=$2 out=$3 display=$4 wait=$5
shift 5
locale=${lang/-/_}
case $lang in
  en) locale=en_US ;; zh-Hans) locale=zh_CN ;; zh-Hant) locale=zh_TW ;; ja) locale=ja_JP ;; ko) locale=ko_KR ;;
  de) locale=de_DE ;; fr) locale=fr_FR ;; es) locale=es_ES ;; it) locale=it_IT ;; nl) locale=nl_NL ;; pl) locale=pl_PL ;;
  ru) locale=ru_RU ;; uk) locale=uk_UA ;; tr) locale=tr_TR ;; th) locale=th_TH ;; vi) locale=vi_VN ;; id) locale=id_ID ;;
  hi) locale=hi_IN ;;
esac
xcrun simctl terminate $udid so.oooo.hanmo 2>/dev/null || true
xcrun simctl status_bar $udid override --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 \
  --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100 2>/dev/null || true
xcrun simctl launch $udid so.oooo.hanmo -AppleLanguages "($lang)" -AppleLocale $locale -pro "$@" >/dev/null
sleep $wait
mkdir -p ${out:h}
if [[ $display != - ]]; then xcrun simctl io $udid screenshot --display=$display $out >/dev/null 2>&1
else xcrun simctl io $udid screenshot $out >/dev/null 2>&1; fi
echo $out
