import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

private struct PanelSection<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 13, weight: .semibold, design: .serif))
                .foregroundStyle(.secondary)
            content
        }
    }
}

private struct ChoiceChip: View {
    let title: LocalizedStringKey
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: selected ? .semibold : .regular))
                .padding(.horizontal, 12)
                .frame(minHeight: 34)
                .background(Capsule().fill(selected ? Color.primary.opacity(0.88) : Color.primary.opacity(0.07)))
                .foregroundStyle(selected ? Color(.systemBackground) : Color.primary)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Rubber

/// The rubber: a round one of a chosen size, or one that empties a guide cell at a touch.
struct EraserPanel: View {
    @ObservedObject var session: DeskSession
    /// The sheet has guides, so there are cells to empty.
    let hasGuides: Bool

    private var mode: EraserMode { hasGuides ? session.eraserMode : .free }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PanelSection(title: "擦除方式") {
                HStack(spacing: 8) {
                    ChoiceChip(title: "自由擦除", selected: mode == .free) { session.eraserMode = .free }
                    ChoiceChip(title: "整格擦除", selected: mode == .cell) { session.eraserMode = .cell }
                        .disabled(!hasGuides)
                        .opacity(hasGuides ? 1 : 0.4)
                }
                Text(hasGuides ? (mode == .cell ? "点一下或划过，整格的字迹一并擦去。" : "像橡皮一样，擦去笔尖划过的地方。")
                               : "整格擦除需要先在纸张设置里开启格线。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if mode == .free {
                PanelSection(title: "橡皮大小") {
                    HStack(spacing: 12) {
                        Slider(value: $session.eraserSize, in: 0.3...8)
                        // A hint of the size, not to scale.
                        ZStack {
                            Circle()
                                .strokeBorder(Color.primary.opacity(0.55), lineWidth: 1.5)
                                .background(Circle().fill(Color.primary.opacity(0.08)))
                                .frame(width: 5 + session.eraserSize * 7, height: 5 + session.eraserSize * 7)
                        }
                        .frame(width: 62, height: 62)
                    }
                    Text("\(String(format: "%.1f", session.eraserSize)) 厘米")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(20)
        .frame(width: 340)
    }
}

// MARK: - 特效

/// 特效: things that happen on the sheet without being part of the work. For now, snow.
struct EffectsPanel: View {
    @ObservedObject var session: DeskSession
    /// The work's snow, nil when it does not snow on it.
    @Binding var snow: SnowEffect?

    private var snowing: Binding<Bool> {
        Binding(get: { snow != nil }, set: { snow = $0 ? SnowEffect(size: session.snowSize) : nil })
    }

    /// Shows a size on the sheet without it being the work's yet.
    var preview: (Double) -> Void = { _ in }
    /// The size under the finger. The work and the desk take it when the slider is let go:
    /// at every step of the way it would have the whole desk laid out again.
    @State private var dragged: Double?

    private var size: Binding<Double> {
        Binding(get: { dragged ?? snow?.size ?? session.snowSize }, set: {
            dragged = $0
            preview($0)
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PanelSection(title: "特效") {
                Toggle(isOn: snowing) {
                    Label("下雪", systemImage: "snowflake")
                        .font(.system(size: 15))
                }
                Text("雪从纸的上方落下，积在笔画上。擦掉笔画，上面的雪也会掉下去。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if snow != nil {
                PanelSection(title: "雪的大小") {
                    HStack(spacing: 12) {
                        Text("小").font(.system(size: 13, design: .serif))
                        Slider(value: size, in: 0...1) { editing in
                            guard !editing, let dragged else { return }
                            snow?.size = dragged
                            session.snowSize = dragged
                            self.dragged = nil
                        }
                        Text("大").font(.system(size: 13, design: .serif))
                    }
                    Text("雪越大，雪花越大，笔画上能积起来的雪也越厚。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(20)
        .frame(width: 340)
        .animation(.easeOut(duration: 0.2), value: snow != nil)
    }
}

// MARK: - 字帖

/// 字帖: a picture under the ink to write over, how strongly it shows and where it lies.
struct CopybookPanel: View {
    @Binding var copybook: Copybook?
    /// The width at which the picture lies whole on the sheet.
    let fittingWidth: (Copybook) -> Double
    /// Called with a picture picked from the photo library or from files.
    let onPick: (UIImage) -> Void
    /// Moves it about by hand on the sheet.
    let onPlace: () -> Void
    let onRemove: () -> Void

    @State private var pickingPhoto = false
    @State private var pickingFile = false
    @State private var photo: PhotosPickerItem?
    @State private var reading = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let c = copybook {
                settings(c)
            } else {
                PanelSection(title: "字帖") {
                    Text("选一张图片铺在纸上，照着它写。图片可以随意移动、缩放、旋转，深浅可调。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        wideButton(reading ? "正在读取…" : "从相册选择", primary: true) { pickingPhoto = true }
                        wideButton("从文件选择", primary: false) { pickingFile = true }
                    }
                    .disabled(reading)
                }
            }
            if failed {
                Text("这张图片读不出来，换一张试试。")
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
            }
        }
        .padding(20)
        .frame(width: 340)
        .photosPicker(isPresented: $pickingPhoto, selection: $photo, matching: .images)
        .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            take(try? Data(contentsOf: url))
        }
        .onChanged(of: photo) { item in
            guard let item else { return }
            reading = true
            failed = false
            Task {
                let data = try? await item.loadTransferable(type: Data.self)
                reading = false
                photo = nil
                take(data)
            }
        }
    }

    private func take(_ data: Data?) {
        if let data, let image = UIImage(data: data) {
            failed = false
            onPick(image)
        } else {
            failed = true
        }
    }

    private func wideButton(_ title: LocalizedStringKey, primary: Bool, destructive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(RoundedRectangle(cornerRadius: 12).fill(destructive ? Color.red : Color.primary.opacity(primary ? 0.88 : 0.1)))
                .foregroundStyle(destructive ? Color.white : primary ? Color(.systemBackground) : Color.primary)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func settings(_ c: Copybook) -> some View {
        // Each of these writes the whole copybook back, so the sheet follows the sliders.
        let opacity = Binding(get: { c.opacity }, set: { v in change { $0.opacity = v; $0.hidden = nil } })
        // Sizes are picked by ratio: each step along the slider grows it by the same share.
        let size = Binding(get: { log2(c.width) }, set: { v in change { $0.width = pow(2, v) } })
        let degrees = Binding(get: { c.rotation * 180 / .pi }, set: { v in
            // Upright and the quarter turns are easy to land on.
            let near = (v / 90).rounded() * 90
            let d = abs(v - near) < 3 ? near : v.rounded()
            change { $0.rotation = d * .pi / 180 }
        })
        PanelSection(title: "字帖") {
            Toggle("显示字帖", isOn: Binding(get: { !c.isHidden }, set: { v in change { $0.hidden = v ? nil : true } }))
                .font(.system(size: 15))
                .padding(.vertical, 6)
                .padding(.horizontal, 14)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        }
        PanelSection(title: "深浅　\(Int((c.opacity * 100).rounded()))%") {
            HStack {
                Text("淡").font(.system(size: 13, design: .serif))
                Slider(value: opacity, in: 0.05...1)
                Text("浓").font(.system(size: 13, design: .serif))
            }
        }
        PanelSection(title: "大小　纸宽的 \(Int((c.width * 100).rounded()))%") {
            HStack {
                Text("小").font(.system(size: 13, design: .serif))
                Slider(value: size, in: -4...2)
                Text("大").font(.system(size: 13, design: .serif))
            }
        }
        PanelSection(title: "旋转　\(Int((c.rotation * 180 / .pi).rounded()))°") {
            HStack {
                Text("左").font(.system(size: 13, design: .serif))
                Slider(value: degrees, in: -180...180)
                Text("右").font(.system(size: 13, design: .serif))
            }
        }
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                wideButton("在纸上摆放", primary: true, action: onPlace)
                wideButton("放回正中", primary: false) {
                    change {
                        $0.cx = 0.5
                        $0.cy = 0.5
                        $0.rotation = 0
                        $0.hidden = nil
                        $0.width = fittingWidth($0)
                    }
                }
            }
            HStack(spacing: 10) {
                Menu {
                    Button("从相册选择") { pickingPhoto = true }
                    Button("从文件选择") { pickingFile = true }
                } label: {
                    Text(reading ? "正在读取…" : "换一张图片")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.1)))
                        .foregroundStyle(Color.primary)
                }
                .disabled(reading)
                wideButton("移除字帖", primary: false, destructive: true, action: onRemove)
            }
        }
        Text("字帖铺在纸面与墨迹之间。分享图片时可以选择不带字帖。")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func change(_ edit: (inout Copybook) -> Void) {
        guard var c = copybook else { return }
        edit(&c)
        copybook = c.clamped()
    }
}

// MARK: - Pencil

/// How the Pencil is read: pressure response and stabilising. Kept between launches.
struct PenPanel: View {
    @ObservedObject var session: DeskSession

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PanelSection(title: "压感灵敏度") {
                HStack {
                    Text("沉稳").font(.system(size: 13, design: .serif))
                    Slider(value: $session.pressure, in: 0...1)
                    Text("灵敏").font(.system(size: 13, design: .serif))
                }
                Text("越灵敏，越轻的力就能把笔按开；偏沉稳时要用力才会写粗。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            PanelSection(title: "防抖强度") {
                HStack {
                    Text("关").font(.system(size: 13, design: .serif))
                    Slider(value: $session.stabilizer, in: 0...1)
                    Text("强").font(.system(size: 13, design: .serif))
                }
                Text("越强，线条越平滑、手抖越不明显，但笔迹会略微慢于手；写小字或快速转折时宜调低。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
        .frame(width: 340)
    }
}

// MARK: - 笔

struct BrushPanel: View {
    @ObservedObject var session: DeskSession

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PanelSection(title: "毛笔") {
                ForEach(BrushKind.presets) { kind in
                    let selected = kind.id == session.brush.id
                    Button {
                        session.brush = kind
                    } label: {
                        HStack(spacing: 12) {
                            BrushHead(kind: kind)
                                .frame(width: 104, height: 38)
                                .shadow(color: .black.opacity(0.3), radius: 2, x: 1, y: 2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(kind.localizedName).font(.system(size: 16, weight: .semibold, design: .serif))
                                Text(kind.localizedDetail).font(.system(size: 12)).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            if selected { Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)) }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(selected ? 0.08 : 0)))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            PanelSection(title: "粗细　最宽约 \(String(format: "%.1f", session.brush.widthCM * session.brushScale)) 厘米") {
                HStack(spacing: 10) {
                    Circle().fill(.primary).frame(width: 5, height: 5)
                    Slider(value: $session.brushScale, in: 0.5...1.8)
                    Circle().fill(.primary).frame(width: 15, height: 15)
                }
            }
            Text("用力下压笔画变粗；放倒 Pencil 可出侧锋；行笔快、墨少时出飞白。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: 340)
    }
}

// MARK: - 墨

struct InkPanel: View {
    @ObservedObject var session: DeskSession

    private var custom: Binding<Color> {
        Binding(
            get: { session.ink.color.rgb.color },
            set: { session.ink.color = InkColor(id: "custom", name: "自调", rgb: RGB($0)) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PanelSection(title: "墨色") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 12) {
                    ForEach(InkColor.presets) { ink in
                        let selected = ink.id == session.ink.color.id
                        Button {
                            session.ink.color = ink
                        } label: {
                            VStack(spacing: 5) {
                                Circle()
                                    .fill(ink.rgb.color)
                                    .frame(width: 38, height: 38)
                                    .overlay(Circle().strokeBorder(Color.primary.opacity(selected ? 0.9 : 0.12), lineWidth: selected ? 2.5 : 1).padding(-4))
                                Text(ink.localizedName).font(.system(size: 12, design: .serif))
                            }
                            .frame(maxWidth: .infinity, minHeight: 64)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    VStack(spacing: 5) {
                        ColorPicker("自调墨色", selection: custom, supportsOpacity: false)
                            .labelsHidden()
                            .frame(width: 38, height: 38)
                        Text("自调").font(.system(size: 12, design: .serif))
                    }
                    .frame(maxWidth: .infinity, minHeight: 64)
                }
            }
            PanelSection(title: "浓淡") {
                HStack {
                    Text("淡").font(.system(size: 13, design: .serif))
                    Slider(value: $session.ink.concentration, in: 0...1)
                    Text("浓").font(.system(size: 13, design: .serif))
                }
            }
            PanelSection(title: "风干速度") {
                HStack {
                    Text("慢").font(.system(size: 13, design: .serif))
                    Slider(value: $session.ink.drying, in: 0...1)
                    Text("快").font(.system(size: 13, design: .serif))
                }
                Text("干得越慢，墨在纸上洇开的时间越长。换墨后需重新蘸墨，笔上旧墨会与新墨相混，可先在笔洗里洗笔。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
        .frame(width: 340)
    }
}

// MARK: - 纸

struct PaperOptions: View {
    @Binding var paperID: String
    @Binding var guide: GuideConfig

    var body: some View {
        PanelSection(title: "纸质") {
            ForEach(PaperKind.presets) { kind in
                let selected = kind.id == paperID
                Button {
                    paperID = kind.id
                } label: {
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(kind.tint.color)
                            .frame(width: 34, height: 34)
                            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.primary.opacity(0.15)))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(kind.localizedName).font(.system(size: 15, weight: .semibold, design: .serif))
                            Text(kind.localizedDetail).font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if selected { Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)) }
                    }
                    .padding(.horizontal, 10)
                    .frame(minHeight: 46)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(selected ? 0.08 : 0)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        PanelSection(title: "辅助线") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(GuideStyle.allCases) { style in
                        ChoiceChip(title: LocalizedStringKey(style.name), selected: guide.style == style) { guide.style = style }
                    }
                }
            }
            if guide.style != .none {
                HStack(spacing: 16) {
                    Stepper("\(guide.rows) 行", value: $guide.rows, in: 1...20)
                    Stepper("\(guide.cols) 列", value: $guide.cols, in: 1...20)
                }
                .font(.system(size: 14))
            }
        }
    }
}

struct PaperSizeOptions: View {
    @Binding var widthCM: Double
    @Binding var heightCM: Double

    var body: some View {
        PanelSection(title: "尺寸　\(Int(widthCM)) × \(Int(heightCM)) 厘米") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 6)], alignment: .leading, spacing: 6) {
                ForEach(PaperSize.presets) { size in
                    ChoiceChip(title: LocalizedStringKey(size.name), selected: size.widthCM == widthCM && size.heightCM == heightCM) {
                        widthCM = size.widthCM
                        heightCM = size.heightCM
                    }
                }
            }
            HStack(spacing: 16) {
                Stepper("宽 \(Int(widthCM))", value: $widthCM, in: 20...140, step: 1)
                Stepper("高 \(Int(heightCM))", value: $heightCM, in: 20...140, step: 1)
            }
            .font(.system(size: 14))
        }
    }
}

struct PaperPanel: View {
    @Binding var artwork: Artwork
    /// Lays out a new blank sheet of the given size.
    let onResize: (Double, Double) -> Void

    @State private var widthCM: Double = 46
    @State private var heightCM: Double = 34
    @State private var confirming = false

    private var sizeChanged: Bool { widthCM != artwork.widthCM || heightCM != artwork.heightCM }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PaperOptions(paperID: $artwork.paperID, guide: $artwork.guide)
                PaperSizeOptions(widthCM: $widthCM, heightCM: $heightCM)
                if sizeChanged {
                    Button {
                        confirming = true
                    } label: {
                        Text("换成这个尺寸的新纸")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.88)))
                            .foregroundStyle(Color(.systemBackground))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(20)
        }
        .frame(width: 360)
        .frame(maxHeight: 640)
        .onAppear {
            widthCM = artwork.widthCM
            heightCM = artwork.heightCM
        }
        .confirmationDialog("换纸会清空当前纸上的字迹", isPresented: $confirming, titleVisibility: .visible) {
            Button("换新纸", role: .destructive) { onResize(widthCM, heightCM) }
            Button("取消", role: .cancel) {}
        }
    }
}

// MARK: - 书桌

struct DeskPanel: View {
    @AppStorage("deskMaterial") private var materialID = DeskMaterial.automaticID
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PanelSection(title: "桌面") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 12) {
                    ForEach(DeskMaterial.presets) { material in
                        let selected = material.id == materialID
                        Button {
                            materialID = material.id
                        } label: {
                            VStack(spacing: 5) {
                                WoodSurface(material: DeskMaterial.find(material.id, dark: scheme == .dark))
                                    .frame(height: 62)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(selected ? 0.9 : 0.12), lineWidth: selected ? 2.5 : 1))
                                Text(material.localizedName).font(.system(size: 12, weight: selected ? .semibold : .regular, design: .serif))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}
