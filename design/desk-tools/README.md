# 笔架上的毛笔和橡皮

在 Blender 5.1.1 里编辑这两个工程。Git LFS 保存 `.blend` 原件，iOS 只用
[`DeskTools` 资源目录](../../apps/ios/Hanmo/Assets.xcassets/DeskTools)里的透明 PNG。
构建 App 无需安装 Blender。

- `brushes.blend` 按 `BrushKind.id` 分成四个场景。小楷用 `xiaokai`，中楷用
  `zhongkai`，大楷用 `dakai`，斗笔用 `dou`。
- `eraser.blend` 的 `eraser` 场景包含橡皮和纸套。

毛笔材质里的 `Ink traces`、`Lacquer` 和 `Brass` 节点组分别控制笔毛残墨、漆面磨痕和铜箍氧化。
在着色器编辑器里调节各组的 `Wear`，设为 0 可还原该材质做旧前的外观。

## 重新渲染

在仓库根目录执行以下命令。若只检出了 LFS 指针，先运行
`git lfs pull --include="design/desk-tools/*.blend"`。

```sh
/Applications/Blender.app/Contents/MacOS/Blender --background --factory-startup \
  --python-exit-code 1 --python design/desk-tools/render.py
```

脚本用 Cycles 覆盖四对毛笔图和一张橡皮图。修改工程时，把受影响的 PNG 一起纳入版本控制。

## 取景和分层

笔尖朝左，笔杆和纸套延伸到画面右边缘。相机正交俯视，每个设计单位渲染为 6 像素。
笔架按 [`DeskObjects.swift`](../../apps/ios/Hanmo/Desk/DeskObjects.swift) 中的尺寸缩放图片，
并根据选中状态添加投影。不要把桌面或投影烘进图片。

每支笔的两个视图层共用相机。`Dry` 渲染整支干笔，`Ink` 用中性灰材质渲染湿笔毛，
并通过 `Handle` 集合的 Holdout 遮去笔斗和笔杆。两张图须保持像素对齐，不要单独裁切。
`BrushHead` 用湿笔毛的透明度限定着色范围，用强光混合保留笔毛的明暗，再根据含墨量从笔尖向笔根渐隐。
