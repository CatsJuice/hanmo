import SwiftUI

private struct PanelSection<Content: View>: View {
    let title: String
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
    let title: String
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
                    Text(String(format: "%.1f 厘米", session.eraserSize))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(20)
        .frame(width: 340)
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
                                Text(kind.name).font(.system(size: 16, weight: .semibold, design: .serif))
                                Text(kind.detail).font(.system(size: 12)).foregroundStyle(.secondary)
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
                                Text(ink.name).font(.system(size: 12, design: .serif))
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
                            Text(kind.name).font(.system(size: 15, weight: .semibold, design: .serif))
                            Text(kind.detail).font(.system(size: 12)).foregroundStyle(.secondary)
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
                        ChoiceChip(title: style.name, selected: guide.style == style) { guide.style = style }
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
                    ChoiceChip(title: size.name, selected: size.widthCM == widthCM && size.heightCM == heightCM) {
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
                                Text(material.name).font(.system(size: 12, weight: selected ? .semibold : .regular, design: .serif))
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
