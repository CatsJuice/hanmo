# 示例作品

作品集第一次打开时出现的十件示例，都不是图片，每件都带着书写记录，可以回放。其中永字、福字和《千字文》是作者在 iPad 上亲手写的（`SampleWorks/` 下的 `yong`、`fu`、`qianziwen`，直接从作品集里拷出），其余七件是让应用自己的笔触引擎和墨迹模拟「写」出来的。

## 怎么来的

1. `make_scripts.py` 把每件作品写成一份笔画脚本（JSON）：每一笔的路径、压力、速度、用哪支笔、什么墨、何时蘸墨。
   - 汉字的笔画中线来自 Make Me a Hanzi，日文来自 KanjiVG，韩文和英文字母在 `letters.py` 里手画。
   - `strokes.py` 按笔画走向决定起收笔：起笔顿、横竖收笔顿、撇和钩出锋、捺一路加重再提起、点由轻到重；字略有歪斜和大小差，按字蘸墨，墨少了自然出飞白。
   - `paintings.py` 画竹、山、梅：山是一笔来回铺满，墨越用越少，山脚淡成雾。
   - 题款下的「翰墨」印是先用朱砂铺满，再用橡皮修方、刻出白文。
2. 应用的 DEBUG 版带着烘焙器（`apps/ios/Hanmo/Samples/SampleBaker.swift`）：在模拟器里按脚本把每一笔喂给笔触引擎，记成和书桌上一样的书写记录（`strokes.bin`），再在白纸上回放一遍，得到缩略图（`thumb.jpg`）和 `_previews/` 里的大图。
3. 结果放进 `apps/ios/Hanmo/Samples/SampleWorks/<名字>/`，随应用打包，每件只有 `meta.json`、`strokes.bin`、`thumb.jpg`，十件一共约 3 MB。`ArtworkStore` 在第一次启动时拷进作品集，再在后台按书写记录逐件回放出墨层（`InkRebuild`），模拟器上十件约半分钟；铺好之前作品集里显示「铺墨中」，打不开。墨层就是回放写出来的，所以回放和作品永远一致。
4. 示例用固定的 id 和较早的日期，多台设备同步时不会重复，在任何一台上删掉或改过都以那次为准。墨层每台设备自己生成，不另外同步。
5. Web 版用同一批示例：`export_web.swift` 把 `strokes.bin` 解开转成 gzip 压缩的 JSON（浮点数据 base64），和 `meta.json`、`thumb.jpg` 一起放进 `apps/web/public/samples/`。浏览器第一次打开时导入 IndexedDB，同样在后台按书写记录铺出墨层（`apps/web/src/rebuild.ts`），铺好前显示「铺墨中」、打不开。iPad 上写的纸比浏览器的模拟分辨率高时，回放时按比例缩放坐标。

## 重新生成

先下载数据（只用于生成，不进应用）：

```bash
mkdir -p data/hanzi data/kanjivg
curl -L -o data/hanzi/graphics.txt https://raw.githubusercontent.com/skishore/makemeahanzi/master/graphics.txt
for c in 古 池 や 蛙 飛 び 込 む 水 の 音 芭 蕉; do h=$(python3 -c "print('%05x' % ord('$c'))"); curl -L -o data/kanjivg/$h.svg https://raw.githubusercontent.com/KanjiVG/kanjivg/master/kanji/$h.svg; done
```

然后烘焙（会编译应用、装到模拟器上跑；可以只烘其中几件）：

```bash
design/samples/bake.sh "$PWD/data" /tmp/hanmo-samples mountains,plum
```

结果在 `/tmp/hanmo-samples/baked/`，`_previews/` 里是大图。满意后把各件的目录拷到 `apps/ios/Hanmo/Samples/SampleWorks/`。改了笔触引擎或纸面模拟之后，墨层会在设备上按新引擎重新生成，但缩略图还是旧的，最好全部重新烘一遍；永字、福字、千字文不在脚本里，烘不出来，引擎改动较大时要在真机上重写，从作品集里拷出 `meta.json`、`strokes.bin`、`thumb.jpg`。

改了 `SampleWorks/` 之后，同步给 Web 版：

```bash
swift design/samples/export_web.swift apps/ios/Hanmo/Samples/SampleWorks apps/web/public/samples
```

每件示例只加一次，按目录名记账：应用记在 `UserDefaults` 的 `samplesOffered`，浏览器记在 `localStorage` 的 `hanmo.samplesOffered`。所以后来新增的示例（如「大雪」）会在升级后补进已有的作品集，删掉的不会回来。想重看全部效果，就删掉应用重装，或清掉站点数据。

「大雪」是在真机上写的，带「下雪」特效（`meta.json` 里的 `snow`），缩略图里已经合成了积雪。Web 版没有特效入口，只有这件示例开着；复制出来的副本不带特效。
