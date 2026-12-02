#!/bin/sh
# 重新生成 App 图标：Python 出纸纹和墨迹图层 → Swift 按高度场做光线步进渲染 → 缩到 1024 放进 AppIcon。
# 用法：make_icon.sh [round|square]   （默认 round：斜俯视的圆砚；square：铺满图标的方形墨盘）
# 依赖：python3、rsvg-convert、ImageMagick（magick）、swiftc。
set -e
cd "$(dirname "$0")"
SHAPE=${1:-round}
B=.build
python3 layers.py "$B" "$SHAPE" >/dev/null
rsvg-convert -w 2048 "$B/paper.svg" -o "$B/paper.png"
MASK=$B/inkmask.png
[ "$SHAPE" = square ] && MASK=$B/inkmask-square.png
rsvg-convert -w 2048 "${MASK%.png}.svg" -o "$MASK"
swiftc -O render.swift -o "$B/render"
"$B/render" "$B/paper.png" "$MASK" "$B/render-$SHAPE.png" 2048 "$SHAPE"
magick "$B/render-$SHAPE.png" -resize 1024x1024 -alpha off ../../apps/ios/Hanmo/Assets.xcassets/AppIcon.appiconset/AppIcon.png
echo "AppIcon.png 已更新（$SHAPE）"
