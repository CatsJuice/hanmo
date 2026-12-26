# 翰墨 Hanmo

在 iPad 上用 Apple Pencil 写毛笔字的拟真书桌，另有一个在浏览器里运行的 Web 版本：[hanmo.oooo.so/app](https://hanmo.oooo.so/app/)。

一张俯视的书桌：桌上铺着纸，旁边是砚台、清水盂和几支毛笔。蘸墨、逼墨、落笔、洗笔，都按真实的顺序来。

![书桌](docs/desk.webp)

## 功能

**墨迹**

- 笔画粗细跟 Pencil 的压力走，放倒笔杆出侧锋，笔毛在转折处会拖在手后面。
- 笔上的墨是会用完的：饱墨时边缘向纸里洇开，墨少或行笔快时出飞白，写几个字就得再蘸。
- 墨在纸上沿纤维渗开、慢慢风干，生宣洇得厉害，熟宣几乎不洇。
- 墨色、浓淡、风干速度都可以调。
- 没有压感的鼠标或手指也有笔锋：停住不动会把笔按下去，落笔是尖的，带着速度提笔会顺势出锋。

![墨迹细节](docs/ink.jpg)

**砚台与清水盂**

- 把笔伸进墨池就是蘸墨，搅动时墨面会跟着流动、起波纹。
- 在砚台边上刮一下是逼墨：多余的墨留在瓷壁上，汇成细流淌回墨池。
- 清水盂用来洗笔，涮得越快洗得越干净，水会越洗越浑，可以换清水。
- 笔上没墨了还往纸上写，会提醒你先去蘸墨。

**纸、笔、书桌**

- 五种纸：生宣、半熟宣、熟宣、毛边纸、洒金红宣，吸水性和手感各不相同。
- 纸张尺寸可设，辅助线有方格、田字格、米字格、九宫格，行列数可调。换纸时旧纸会被揉成一团扔进竹纸篓，新纸从上往下铺开。

![铺一张纸](docs/web-new-sheet.webp)

- 字帖：选一张图片铺在纸面与墨迹之间照着写，可以随意移动、缩放、旋转，深浅可调；分享图片时可以选择不带字帖。

![字帖](docs/web-copybook.webp)

- 四支笔：小楷、中楷、大楷、斗笔，粗细、压感灵敏度和防抖可调。
- 橡皮：自由擦按笔头大小擦，整格擦点一下就清空辅助线里的一格，一次拖动算一步撤销。
- 默认桌面跟随系统深浅色，另有十一种材质可选（从胡桃木到纯白）。
- 横竖屏都能写：竖屏时砚台、清水盂和笔收进底部的托盘。
- 双指缩放和平移，双指轻点撤销、三指轻点重做，撤销最多 200 步。

![桌面材质](docs/desk-materials.webp)

<p>
  <img src="docs/desk-portrait.webp" width="49%" alt="竖屏书桌">
  <img src="docs/gallery-portrait-dark.webp" width="49%" alt="深色模式的作品集">
</p>

**作品集与分享**

- 每件作品单独保存，自动存盘，并通过 iCloud 在设备间同步（Web 版存在浏览器本地）。
- 网格和瀑布流两种视图，文件夹、多选批量移动与删除、拖到文件夹里归档、复制作品。
- 分享前可以预览，并选择隐藏辅助线，或者连纸一起去掉、只导出透明底的墨迹 PNG。
- 示例作品：第一次打开时作品集里有十件示例——静夜思条幅、永字、洒金福字、千字文、墨竹、远山、红梅、芭蕉俳句、韩文、英文，永字、福字、千字文是亲手写的，其余是用本应用的笔墨模拟写出来的，都能回放。
- 书写回放：按原来的笔顺和节奏在白纸上重写一遍，可暂停、从头、1–8 倍速。书桌顶栏或作品集长按菜单进入，iPad 上可导出 1080p 或 4K 的 MP4 视频（Web 版暂不能导出视频）。

![作品集](docs/gallery.webp)

## 运行

仓库是一个 pnpm monorepo：

| 目录 | 内容 |
| --- | --- |
| `apps/ios` | iPad 应用（SwiftUI + Metal） |
| `apps/web` | Web 版本（React + WebGL2） |
| `apps/site` | 官网、隐私政策、支持页（模板 + 八种语言的文案，生成静态 HTML） |
| `packages/core` | 纸、笔、墨、书桌的参数，笔触引擎，示范笔画（TypeScript，与平台无关） |
| `packages/render` | 纸面、砚台、桌面的 WebGL2 渲染与模拟（由 Metal 着色器移植） |

### iPad

需要 Xcode 和 [XcodeGen](https://github.com/yonaskolb/XcodeGen)，iPad 系统 iPadOS 17 及以上。

```bash
cd apps/ios && xcodegen generate
```

```bash
open apps/ios/Hanmo.xcodeproj
```

装到真机前，把 `apps/ios/project.yml` 里的 `DEVELOPMENT_TEAM` 换成你自己的开发团队 ID。

没有 Pencil 也能用手指写，只是没有压力和倾斜，粗细改由行笔快慢决定。在模拟器里加启动参数 `-openDesk -demo` 可以直接打开书桌并自动写一组示范笔画。

### Web

需要 Node 20+ 和 pnpm，浏览器需支持 WebGL2 与 `EXT_color_buffer_float`（新版 Chrome、Edge、Safari、Firefox 均可）。

```bash
pnpm install
```

```bash
pnpm dev
```

打开 http://localhost:5178 。网址加 `?demo` 直接打开书桌并写示范笔画。`pnpm build` 输出静态文件到 `apps/web/dist`，可部署到任意静态托管。

线上地址：https://hanmo.oooo.so/ （官网），网页版在 [/app](https://hanmo.oooo.so/app/)。官网有简体中文、繁体中文、英文、日文、韩文、法文、德文、西班牙文八种语言，页面由 `apps/site/pages.mjs` 的模板和 `apps/site/locales/` 的文案经 `pnpm build:site` 生成；首页 iPad 里先放一张作品集的图，页面空闲后换成真正的网页版。官网、`/privacy`、`/support` 推送到 `main` 后由 Cloudflare Workers Builds 执行 `pnpm build:pages`，把它们和网页版拼进 `_site/`，再用 `wrangler deploy` 部署（配置见 `wrangler.jsonc`）。本地也可以 `pnpm cf:deploy`。

![Web 版](docs/web-desk.webp)

- 支持手写笔的压力与倾斜（Pointer Events），也能用鼠标或手指写；用鼠标时光标就是手里那支笔的笔头，带着墨色和阴影。
- 双指或 ⌘/Ctrl + 滚轮缩放，滚轮或鼠标中键/右键拖动平移，⌘Z / ⇧⌘Z 撤销重做。
- 作品存在浏览器的 IndexedDB 里，设置存在 localStorage。

## 实现

- 界面用 SwiftUI，纸面和砚台各是一个 Metal 视图。
- 纸上的墨按吸光度累积（Beer–Lambert），分成"还在水里能流动的"和"已经定在纸上的"两层，每帧做毛细流动、蒸发和定色。
- 笔头是一个被笔根拖着走的笔尖，牵引长度随压力和倾斜变化，由此得到藏锋、中锋、侧锋。
- 砚台里的墨是一个小型流体求解器，瓷壁上的墨膜另用一张更细的网格模拟。

iPad 应用代码结构（`apps/ios` 下）：

| 目录 | 内容 |
| --- | --- |
| `Hanmo/Ink` | 笔触引擎、纸面渲染与模拟 |
| `Hanmo/Inkstone` | 砚台和清水盂 |
| `Hanmo/Shaders` | Metal 着色器 |
| `Hanmo/Desk` | 书桌界面、桌上物件、设置面板。毛笔和橡皮的 Blender 工程与出图方法见 [design/desk-tools](design/desk-tools/README.md) |
| `Hanmo/Gallery` | 作品集 |
| `Hanmo/Models` | 纸、笔、墨的参数和作品存储 |
| `Hanmo/Samples` | 示例作品（`SampleWorks`）和生成它们的烘焙器，见 [design/samples](design/samples/README.md) |

Web 版把同一套模型、笔触引擎和着色器移植到 TypeScript 与 GLSL ES 3.0，墨迹效果与 iPad 版一致；为照顾普通电脑的显卡，纸面模拟分辨率略低。

## 致谢

示例作品里汉字的笔画中线来自 [Make Me a Hanzi](https://github.com/skishore/makemeahanzi)（Arphic Public License），日文的来自 [KanjiVG](https://kanjivg.tagaini.net)（© Ulrich Apel，CC BY-SA 3.0），俳句那件示例作品同样以 CC BY-SA 3.0 提供。
