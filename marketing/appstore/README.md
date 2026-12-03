# App Store 物料

翰墨在 App Store Connect 上每个本地化语言的元数据和截图。PNG 用 Git LFS 存（见仓库根目录的 `.gitattributes`），clone 或 pull 前先跑一次 `git lfs install`。

## 目录

```
marketing/appstore/metadata.json                 名称、副标题、推广文本、关键词、描述（每个 App Store Connect 语言一份）
marketing/appstore/<lang>/<set>/NN-<slide>.png   截图，sRGB，RGB 无 alpha，按文件名顺序上传
marketing/appstore/tools/                        截图、套壳的脚本和标题文案（copy.json）
```

| Set | 尺寸（px） | App Store Connect 里的显示尺寸 | 截图里的设备 |
| --- | --- | --- | --- |
| `iphone-6.9` | 1320 × 2868 | iPhone 6.9″ | iPhone 18 Pro Max 银色 |
| `iphone-6.3` | 1206 × 2622 | iPhone 6.3″ | 同上，等比缩小 |
| `ipad-13` | 2064 × 2752 | iPad 13″ | iPad Pro 13″ 银色 |
| `iphone-duo` | 2853 × 2007、2007 × 2853（内屏横、竖）、1398 × 2034（外屏） | iPhone Duo，一组里混着放 | iPhone Duo 星光白，展开或合上 |

每个 set 是 8 张（iPhone Duo 9 张）：作品集、书桌、墨、纸、书写回放、桌面材质、毛笔、分享；iPhone Duo 是展开横放的作品集和书桌、竖放的书桌和墨、外屏的作品集和毛笔、回放、纸、桌面材质。

| 文件夹 | metadata.json 的 key（App Store Connect 语言） |
| --- | --- |
| `zh-Hans` | `zh-Hans` 简体中文（App 的源语言） |
| `en` | `en-US`，其他英语区可以沿用 |
| `zh-Hant` | `zh-Hant` |
| `ja`、`ko`、`it`、`pl`、`pt-BR`、`ru`、`uk`、`tr`、`th`、`vi`、`id`、`hi` | 同名 |
| `de`、`fr`、`es`、`nl` | `de-DE`、`fr-FR`、`es-ES`、`nl-NL`；`fr`、`es` 也可用于加拿大法语、墨西哥西语 |

`_urls` 是营销、支持、隐私政策的网址，所有语言共用。字数都在 App Store 的上限内，有几项正好顶格，改字时注意：fr 的名称（30/30），es、it、pt-BR、uk 的关键词（100/100），pl、ru、uk、vi 的副标题（30/30）。

## 怎么做的

截图里的画面都是 App 自己的 Debug 版在各语言下的真实界面；机身是 Apple Design Resources 里的产品外框（`tools/assets`），正面平放，屏幕区域就是外框中间透明的洞，截图按洞的形状裁切。

1. 编译 Debug 版到 `build/appstore-dd`：
   `xcodebuild -project apps/ios/Hanmo.xcodeproj -scheme Hanmo -configuration Debug -destination 'generic/platform=iOS Simulator' -derivedDataPath build/appstore-dd build`，
   然后 `xcrun simctl install` 到下面三台模拟器。
2. `tools/capture.sh <target> <lang,...|all>` 截原始画面到 `build/raw`（git 忽略）。
   - 用专门的模拟器，按名字找：`HM-Shots-iPhone-17-Pro-Max`、`HM-Shots-iPad-Pro-13-inch-M5-12GB`、`HM-Shots-iPhone-Duo`（iOS 27.1），用 `xcrun simctl create` 建。
   - 场景靠 Debug 版的启动参数：`-openDesk -shotWork <示例作品 id>` 打开某件作品，`-shotPanel <brush|ink|paper|desk|pen|share|copybook>` 打开面板，`-shotReplay YES` 开始回放；`-pro` 跳过付费墙。
   - 第一次装好后先打开一次作品集，等示例作品"上墨"完再截。
   - iPhone Duo 的姿态没有命令行开关，要在模拟器里改（或用 Claude 的模拟器工具 `set_posture` / `rotate`）：
     展开横放截 `duo-inner`，再逆时针转成竖放截 `duo-upright`，合上截 `duo-outer`。
3. `node tools/build.mjs <lang,...|all> <set,...|all>` 把截图放进机身、排上标题，按商店尺寸输出到 `<lang>/<set>/`。需要 Playwright 和 Microsoft Edge（`PLAYWRIGHT_DIR`、`BROWSER` 可以改路径）以及 ffmpeg。

标题文案在 `tools/copy.json`，每个 key 是 [标题, 副标题]；版式在 `tools/slides.mjs`。
