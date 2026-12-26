import Metal
import SwiftUI
import UIKit

// MARK: - Pictures of a blank sheet

/// Draws blank sheets with the paper renderer itself, so the preview is the paper as it will be
/// laid. One renderer each for the large preview and for the small pictures of 常用纸样, so the
/// two do not keep resizing each other's textures.
@MainActor
final class SheetPictures {
    static let preview = SheetPictures()
    static let thumbnails = SheetPictures(cached: true)

    private var renderer: PaperRenderer?
    private var made: (w: Int, h: Int, detail: Float)?
    private let cached: Bool
    private var cache: [SheetSpec: UIImage] = [:]
    private var memoryObserver: NSObjectProtocol?

    private init(cached: Bool = false) {
        self.cached = cached
        memoryObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.renderer = nil
                self?.made = nil
                self?.cache.removeAll()
            }
        }
    }

    /// The sheet with its guides, `longSide` pixels along its longer side.
    func picture(_ spec: SheetSpec, decor: Decor? = nil, diamond: Bool = false, longSide: Int) -> UIImage? {
        // A sheet's own decoration unless another is given (a couplet's).
        let decor = decor ?? spec.decor
        if cached, decor == nil, !diamond, let kept = cache[spec] { return kept }
        if renderer == nil, let device = MTLCreateSystemDefaultDevice() { renderer = PaperRenderer(device: device) }
        guard let renderer, spec.widthCM > 0, spec.heightCM > 0 else { return nil }
        // The paper is simulated small and its detail drawn at the size asked for.
        let simSide = min(560, max(64, longSide))
        let k = Double(simSide) / max(spec.widthCM, spec.heightCM)
        let w = max(8, Int((spec.widthCM * k).rounded())), h = max(8, Int((spec.heightCM * k).rounded()))
        let detail = Float(max(1, Double(longSide) / Double(simSide)))
        let paperChanged = renderer.paper.id != spec.paperID
        renderer.paper = spec.paper
        if made?.w != w || made?.h != h || made?.detail != detail {
            // Lays fresh paper too.
            renderer.resize(width: w, height: h, detail: detail)
            made = (w, h, detail)
        } else if paperChanged {
            renderer.regeneratePaper()
        }
        renderer.pxPerCM = Float(k)
        renderer.guide = spec.guide
        renderer.setDecorImage(decor.flatMap {
            DecorPainter.image($0, widthCM: spec.widthCM, heightCM: spec.heightCM,
                               layout: spec.guide.layout(widthCM: spec.widthCM, heightCM: spec.heightCM), longSide: longSide,
                               diamond: diamond)
        })
        renderer.diamond = diamond
        let image = renderer.image(maxSide: longSide)
        if cached, decor == nil, !diamond, let image { cache[spec] = image }
        return image
    }
}

// MARK: - The editor

/// 铺一张纸: the sheet drawn large on the desk, and everything about it beside. Used to lay a
/// new sheet from the gallery and to change the sheet on the desk.
struct SheetEditor: View {
    @Binding var spec: SheetSpec
    @EnvironmentObject private var store: ArtworkStore
    @EnvironmentObject private var pro: ProStore
    /// Width over height while 锁定比例 is on.
    @State private var ratio: Double?
    @State private var naming = false
    @State private var newName = ""
    @State private var renaming: SheetPreset?
    @State private var renamed = ""
    @State private var paywall = false

    var body: some View {
        GeometryReader { geo in
            if geo.size.width >= 700 {
                HStack(spacing: 0) {
                    SheetPreview(spec: $spec, ratio: ratio)
                    Divider()
                    inspector.frame(width: 384)
                }
            } else {
                VStack(spacing: 0) {
                    SheetPreview(spec: $spec, ratio: ratio)
                        .frame(height: min(360, max(220, geo.size.height * 0.4)))
                    Divider()
                    inspector
                }
            }
        }
        .alert("存为常用", isPresented: $naming) {
            TextField("名称", text: $newName)
            Button("取消", role: .cancel) {}
            Button("保存") {
                let name = newName.trimmingCharacters(in: .whitespaces)
                store.savePreset(name: name.isEmpty ? defaultName : name, spec: spec)
            }
        } message: {
            Text("纸质、尺寸和格子一起存下来，下次一点就铺好。")
        }
        .alert("重命名", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("名称", text: $renamed)
            Button("取消", role: .cancel) {}
            Button("好") {
                let name = renamed.trimmingCharacters(in: .whitespaces)
                if let renaming, !name.isEmpty { store.renamePreset(renaming.id, to: name) }
            }
        }
        .sheet(isPresented: $paywall) { PaywallView(reason: .decor) }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
            }
        }
    }

    private var defaultName: String {
        String(localized: "\(spec.guide.style == .none ? spec.paper.localizedName : spec.guide.style.localizedName) \(cm(spec.widthCM))×\(cm(spec.heightCM))")
    }

    private var inspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                presetsSection
                paperSection
                sizeSection
                guideSection
                // A plain sheet is mostly for practice: its decoration is there, folded away.
                DecorSection(decor: $spec.decor, paperID: spec.paperID, sample: spec, startsOpen: false)
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    // MARK: 常用

    private var presetsSection: some View {
        EditorSection(title: "常用") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(SheetPreset.builtIn) { preset in
                        PresetCard(preset: preset, selected: preset.spec == spec) { spec = preset.spec }
                    }
                    ForEach(store.presets) { preset in
                        PresetCard(preset: preset, selected: preset.spec == spec) { spec = preset.spec }
                            .contextMenu {
                                Button {
                                    renamed = preset.name
                                    renaming = preset
                                } label: { Label("重命名", systemImage: "pencil") }
                                Button(role: .destructive) {
                                    store.deletePreset(preset.id)
                                } label: { Label("删除", systemImage: "trash") }
                            }
                    }
                    Button {
                        if spec.decor?.needsPro == true, !pro.isPro {
                            paywall = true
                        } else {
                            newName = ""
                            naming = true
                        }
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: "plus").font(.system(size: 18, weight: .medium))
                            Text("存为常用").font(.system(size: 13, weight: .medium))
                        }
                        .foregroundStyle(Color.accentInk)
                        .frame(width: 104, height: 124)
                        .background(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentInk.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
                    }
                    .buttonStyle(.plain)
                }
                .padding(2)
            }
        }
    }

    // MARK: 纸质

    private var paperSection: some View {
        EditorSection(title: "纸质", summary: spec.paper.localizedDetail) {
            PaperRow(paperID: $spec.paperID)
        }
    }

    // MARK: 尺寸

    private var sizeSection: some View {
        EditorSection(title: "尺寸", summary: String(localized: "\(cm(spec.widthCM)) × \(cm(spec.heightCM)) 厘米")) {
            FlowChips(items: PaperSize.presets) { size in
                EditorChip(title: LocalizedStringKey(size.name), selected: size.widthCM == spec.widthCM && size.heightCM == spec.heightCM) {
                    spec.widthCM = size.widthCM
                    spec.heightCM = size.heightCM
                    if ratio != nil { ratio = size.widthCM / size.heightCM }
                }
            }
            HStack(spacing: 8) {
                ScrubField(label: "宽", value: Binding(get: { spec.widthCM }, set: { setWidth($0) }),
                           range: SheetSpec.sizeRange, step: 1, unit: "cm")
                ScrubField(label: "高", value: Binding(get: { spec.heightCM }, set: { setHeight($0) }),
                           range: SheetSpec.sizeRange, step: 1, unit: "cm")
            }
            HStack(spacing: 6) {
                EditorChip(title: "横竖互换", systemImage: "arrow.left.arrow.right", selected: false) {
                    (spec.widthCM, spec.heightCM) = (spec.heightCM, spec.widthCM)
                    if let r = ratio { ratio = 1 / r }
                }
                EditorChip(title: "锁定比例", systemImage: ratio == nil ? "lock.open" : "lock", selected: ratio != nil) {
                    ratio = ratio == nil ? spec.widthCM / spec.heightCM : nil
                }
            }
        }
    }

    private func setWidth(_ w: Double) {
        spec.widthCM = w
        if let ratio { spec.heightCM = clampSize((w / ratio).rounded()) }
    }

    private func setHeight(_ h: Double) {
        spec.heightCM = h
        if let ratio { spec.widthCM = clampSize((h * ratio).rounded()) }
    }

    // MARK: 格子

    private var guideSummary: String {
        guard spec.guide.style != .none else { return "" }
        guard let l = spec.guide.layout(widthCM: spec.widthCM, heightCM: spec.heightCM) else { return String(localized: "格子太小了") }
        let size = spec.guide.fit == .square ? String(localized: "\(cm(l.cellCM.x)) 厘米见方")
                                             : "\(cm(l.cellCM.x)) × \(cm(l.cellCM.y)) cm"
        return String(localized: "\(l.cols) × \(l.rows) 格 · \(size)")
    }

    private var guideSection: some View {
        let layout = spec.guide.layout(widthCM: spec.widthCM, heightCM: spec.heightCM)
        return EditorSection(title: "格子", summary: guideSummary) {
            FlowChips(items: GuideStyle.allCases) { style in
                EditorChip(title: LocalizedStringKey(style.name), selected: spec.guide.style == style, icon: { GuideIcon(style: style) }) {
                    spec.guide.style = style
                }
            }
            if spec.guide.style != .none {
                HStack(spacing: 8) {
                    Picker("排法", selection: $spec.guide.fit) {
                        ForEach(GuideFit.allCases) { Text(LocalizedStringKey($0.name)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 220)
                    if spec.guide.fit == .square {
                        EditorChip(title: "行数随纸张", selected: spec.guide.autoRows) { spec.guide.autoRows.toggle() }
                    }
                }
                GridPicker(cols: layout?.cols ?? spec.guide.cols, rows: layout?.rows ?? spec.guide.rows) { c, r in
                    spec.guide.cols = c
                    spec.guide.rows = r
                    spec.guide.autoRows = false
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ScrubField(label: "列", value: Binding(get: { Double(spec.guide.cols) }, set: { spec.guide.cols = Int($0) }),
                               range: Double(GuideConfig.countRange.lowerBound)...Double(GuideConfig.countRange.upperBound), step: 1)
                    ScrubField(label: "行", value: Binding(get: { Double(layout?.rows ?? spec.guide.rows) },
                                                          set: { spec.guide.rows = Int($0); spec.guide.autoRows = false }),
                               range: Double(GuideConfig.countRange.lowerBound)...Double(GuideConfig.countRange.upperBound), step: 1)
                    ScrubField(label: "留白", value: Binding(get: { (spec.guide.margin * 100).rounded() }, set: { spec.guide.margin = $0 / 100 }),
                               range: GuideConfig.marginRange.lowerBound * 100...GuideConfig.marginRange.upperBound * 100, step: 1, unit: "%")
                    ScrubField(label: "格间距", value: $spec.guide.gap, range: GuideConfig.gapRange, step: 0.5, unit: "cm")
                }
                Text("数字可以直接输入，也可以按住左右拖。在小网格上按住划过，选出几列几行。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private func clampSize(_ v: Double) -> Double { min(SheetSpec.sizeRange.upperBound, max(SheetSpec.sizeRange.lowerBound, v)) }

/// Centimetres as the editor shows them: whole numbers bare, others to a tenth.
func cm(_ v: Double) -> String {
    let r = (v * 10).rounded() / 10
    return r == r.rounded() ? String(Int(r)) : String(format: "%.1f", r)
}

extension Color {
    /// 朱砂, for what is chosen.
    static let accentInk = Color(red: 0.74, green: 0.2, blue: 0.12)
}

extension SheetSpec {
    init(_ work: Artwork) {
        self.init(paperID: work.paperID, widthCM: work.widthCM, heightCM: work.heightCM, guide: work.guide, decor: work.decor)
    }
}

extension SheetPreset {
    /// Ones that come with the app, ahead of the user's own.
    static let builtIn: [SheetPreset] = [
        SheetPreset(id: UUID(uuidString: "5E5E0001-0000-4000-8000-000000000001")!, name: "米字练习",
                    spec: SheetSpec(paperID: "sheng", widthCM: 46, heightCM: 34,
                                    guide: GuideConfig(style: .mi, rows: 4, cols: 6, fit: .square, autoRows: true))),
        SheetPreset(id: UUID(uuidString: "5E5E0001-0000-4000-8000-000000000002")!, name: "小楷方格",
                    spec: SheetSpec(paperID: "shu", widthCM: 34, heightCM: 46,
                                    guide: GuideConfig(style: .grid, rows: 12, cols: 10, margin: 0.07, fit: .square, autoRows: true))),
        SheetPreset(id: UUID(uuidString: "5E5E0001-0000-4000-8000-000000000003")!, name: "九宫斗方",
                    spec: SheetSpec(paperID: "banshu", widthCM: 50, heightCM: 50,
                                    guide: GuideConfig(style: .jiugong, rows: 3, cols: 3, margin: 0.08, gap: 1))),
        SheetPreset(id: UUID(uuidString: "5E5E0001-0000-4000-8000-000000000004")!, name: "回宫条幅",
                    spec: SheetSpec(paperID: "sheng", widthCM: 34, heightCM: 100,
                                    guide: GuideConfig(style: .huigong, rows: 6, cols: 2, fit: .square, autoRows: true))),
    ]
}

// MARK: - Preview

/// The sheet lying on the desk, with its measurements. Its bottom right corner can be dragged
/// to change the size.
private struct SheetPreview: View {
    @Binding var spec: SheetSpec
    let ratio: Double?
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?
    @State private var shown: SheetSpec?
    /// While the corner is dragged: the size it started at and the scale it is drawn at.
    @State private var drag: (w: Double, h: Double, scale: CGFloat)?

    private struct Key: Equatable {
        var spec: SheetSpec
        var side: Int
    }

    var body: some View {
        GeometryReader { geo in
            let pad: CGFloat = geo.size.width < 500 ? 40 : 60
            let fit: CGFloat = min((geo.size.width - 2 * pad) / CGFloat(spec.widthCM), (geo.size.height - 2 * pad) / CGFloat(spec.heightCM))
            let scale = max(0.1, drag?.scale ?? fit)
            let size = CGSize(width: spec.widthCM * scale, height: spec.heightCM * scale)
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let frame = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
            // Drawn a little larger than shown on a small screen, in steps, so a drag does not
            // ask for a new size of picture at every point.
            let side = min(1600, max(320, Int((max(size.width, size.height) * displayScale / 160).rounded(.up)) * 160))
            ZStack {
                WoodSurface()
                Group {
                    if let image {
                        Image(uiImage: image).resizable().interpolation(.high)
                    } else {
                        Rectangle().fill(spec.paper.tint.color)
                    }
                }
                .frame(width: size.width, height: size.height)
                .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
                .position(center)
                .accessibilityLabel("纸张预览")
                .accessibilityValue("\(cm(spec.widthCM)) × \(cm(spec.heightCM)) 厘米")
                Measure(text: "\(cm(spec.widthCM)) cm")
                    .position(x: center.x, y: frame.minY - 20)
                Measure(text: "\(cm(spec.heightCM)) cm")
                    .rotationEffect(.degrees(-90))
                    .position(x: frame.maxX + 22, y: center.y)
                Circle()
                    .fill(.white)
                    .overlay(Circle().strokeBorder(Color.accentInk, lineWidth: 2))
                    .frame(width: 24, height: 24)
                    .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
                    .position(x: frame.maxX, y: frame.maxY)
                    .gesture(cornerDrag(scale: scale))
                    .accessibilityHidden(true)
            }
            .clipped()
            .task(id: Key(spec: spec, side: side)) {
                image = SheetPictures.preview.picture(spec, longSide: side)
            }
        }
    }

    private func cornerDrag(scale: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { g in
                let start = drag ?? (spec.widthCM, spec.heightCM, scale)
                if drag == nil { drag = start }
                // The sheet stays centred, so the corner moves half as far as the sheet grows.
                var w = clampSize((start.w + 2 * g.translation.width / start.scale).rounded())
                var h = clampSize((start.h + 2 * g.translation.height / start.scale).rounded())
                if let ratio {
                    if abs(g.translation.width) >= abs(g.translation.height) { h = clampSize((w / ratio).rounded()) } else { w = clampSize((h * ratio).rounded()) }
                }
                if w != spec.widthCM { spec.widthCM = w }
                if h != spec.heightCM { spec.heightCM = h }
            }
            .onEnded { _ in drag = nil }
    }
}

private struct Measure: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 12.5, weight: .medium).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(.black.opacity(0.5)))
            .fixedSize()
    }
}

// MARK: - Parts

/// One group of settings, under a heading that folds it away.
private struct EditorSection<Content: View>: View {
    let title: LocalizedStringKey
    var summary: String = ""
    @ViewBuilder var content: Content
    @State private var open: Bool

    init(title: LocalizedStringKey, summary: String = "", startsOpen: Bool = true, @ViewBuilder content: () -> Content) {
        self.title = title
        self.summary = summary
        self.content = content()
        _open = State(initialValue: startsOpen)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.snappy(duration: 0.25)) { open.toggle() }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title).font(.system(size: 14, weight: .semibold, design: .serif))
                    Spacer(minLength: 8)
                    Text(summary)
                        .font(.system(size: 12.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(open ? 0 : -90))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? Text("已展开") : Text("已收起"))
            if open { content }
        }
        .padding(.vertical, 14)
        .overlay(alignment: .bottom) { Divider() }
    }
}

private struct EditorChip<Icon: View>: View {
    let title: LocalizedStringKey
    var systemImage: String?
    let selected: Bool
    @ViewBuilder var icon: Icon
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage { Image(systemName: systemImage).font(.system(size: 13)) }
                icon
                Text(title).font(.system(size: 14, weight: selected ? .semibold : .regular)).lineLimit(1)
            }
            .padding(.horizontal, 11)
            .frame(minHeight: 36)
            .background(RoundedRectangle(cornerRadius: 9).fill(selected ? Color.primary.opacity(0.88) : Color.primary.opacity(0.07)))
            .foregroundStyle(selected ? Color(.systemBackground) : Color.primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension EditorChip where Icon == EmptyView {
    init(title: LocalizedStringKey, systemImage: String? = nil, selected: Bool, action: @escaping () -> Void) {
        self.init(title: title, systemImage: systemImage, selected: selected, icon: { EmptyView() }, action: action)
    }
}

/// Chips that wrap onto as many lines as they need.
private struct FlowChips<Item: Hashable, Chip: View>: View {
    let items: [Item]
    @ViewBuilder var chip: (Item) -> Chip

    var body: some View {
        Flow(spacing: 6) {
            ForEach(items, id: \.self) { chip($0) }
        }
    }
}

private struct Flow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [(items: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(items: [Int], width: CGFloat, height: CGFloat)] = []
        var current: (items: [Int], width: CGFloat, height: CGFloat) = ([], 0, 0)
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            let next = current.items.isEmpty ? size.width : current.width + spacing + size.width
            if next > width, !current.items.isEmpty {
                rows.append(current)
                current = ([i], size.width, size.height)
            } else {
                current = (current.items + [i], next, max(current.height, size.height))
            }
        }
        if !current.items.isEmpty { rows.append(current) }
        return rows
    }
}

/// A number that can be typed, stepped, or changed by pressing on it and dragging sideways.
private struct ScrubField: View {
    let label: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    var unit: String = ""
    @State private var text = ""
    @State private var start: Double?
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 2) {
            Text(label)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
            TextField("", text: $text)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .font(.system(size: 16).monospacedDigit())
                .focused($focused)
                .onSubmit(commit)
            if !unit.isEmpty {
                Text(unit).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Button { set(value - step) } label: {
                Image(systemName: "minus").frame(width: 26, height: 40).contentShape(Rectangle())
            }
            Button { set(value + step) } label: {
                Image(systemName: "plus").frame(width: 26, height: 40).contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.primary)
        .padding(.leading, 10)
        .padding(.trailing, 2)
        .frame(minHeight: 44)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06)))
        .overlay {
            if start != nil { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentInk, lineWidth: 1.5) }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(
            DragGesture(minimumDistance: 6)
                .onChanged { g in
                    guard !focused else { return }
                    let from = start ?? value
                    if start == nil { start = from }
                    // A step for every few points: finer for half centimetres.
                    let per: CGFloat = step < 1 ? 9 : 6
                    set(from + Double((g.translation.width / per).rounded()) * step)
                }
                .onEnded { _ in start = nil }
        )
        .onAppear { text = show(value) }
        .onChange(of: text) { _, new in
            guard focused, let v = Double(new.replacingOccurrences(of: ",", with: ".")) else { return }
            let snapped = (v / step).rounded() * step
            if range.contains(snapped), snapped != value { value = snapped }
        }
        .onChange(of: value) { _, new in if !focused { text = show(new) } }
        .onChange(of: focused) { _, now in if !now { commit() } }
        .onDisappear { if focused { commit() } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .accessibilityValue("\(show(value)) \(unit)")
        .accessibilityAdjustableAction { direction in
            set(value + (direction == .increment ? step : -step))
        }
    }

    private func set(_ v: Double) {
        let snapped = (v / step).rounded() * step
        let clamped = min(range.upperBound, max(range.lowerBound, snapped))
        if clamped != value { value = clamped }
        if !focused { text = show(clamped) }
    }

    private func commit() {
        if let v = Double(text.replacingOccurrences(of: ",", with: ".")) { set(v) }
        text = show(value)
    }

    private func show(_ v: Double) -> String { cm(v) }
}

/// A small grid to sweep across: where the finger lifts is how many columns and rows.
private struct GridPicker: View {
    let cols: Int
    let rows: Int
    let onPick: (Int, Int) -> Void
    @State private var hover: (c: Int, r: Int)?
    private let maxCols = 12, maxRows = 8

    var body: some View {
        GeometryReader { geo in
            let cell = geo.size.width / CGFloat(maxCols)
            let shown = hover ?? (cols, rows)
            Canvas { ctx, _ in
                for r in 0..<maxRows {
                    for c in 0..<maxCols {
                        let rect = CGRect(x: CGFloat(c) * cell + 1.5, y: CGFloat(r) * cell + 1.5, width: cell - 3, height: cell - 3)
                        let on = c < shown.c && r < shown.r
                        let path = Path(roundedRect: rect, cornerRadius: 3)
                        if on {
                            ctx.fill(path, with: .color(hover != nil ? Color.accentInk : Color.accentInk.opacity(0.25)))
                        } else {
                            ctx.fill(path, with: .color(Color(.systemBackground)))
                            ctx.stroke(path, with: .color(Color.primary.opacity(0.12)), lineWidth: 1)
                        }
                    }
                }
            }
            .overlay(alignment: .topTrailing) {
                if let hover {
                    Text("\(hover.c) 列 × \(hover.r) 行")
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Capsule().fill(.regularMaterial))
                        .padding(6)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { hover = at($0.location, cell: cell) }
                    .onEnded {
                        let p = at($0.location, cell: cell)
                        hover = nil
                        onPick(p.c, p.r)
                    }
            )
            .onContinuousHover { phase in
                if case .active(let location) = phase { hover = at(location, cell: cell) } else { hover = nil }
            }
        }
        .aspectRatio(CGFloat(maxCols) / CGFloat(maxRows), contentMode: .fit)
        .frame(maxWidth: 300)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
        .accessibilityElement()
        .accessibilityLabel("行列")
        .accessibilityValue("\(cols) 列 × \(rows) 行")
    }

    private func at(_ p: CGPoint, cell: CGFloat) -> (c: Int, r: Int) {
        (min(maxCols, max(1, Int(p.x / cell) + 1)), min(maxRows, max(1, Int(p.y / cell) + 1)))
    }
}

/// A little picture of each kind of guide.
private struct GuideIcon: View {
    let style: GuideStyle

    var body: some View {
        Canvas { ctx, size in
            let r = CGRect(origin: .zero, size: size).insetBy(dx: 1.5, dy: 1.5)
            let frame = Path(r)
            if style == .none {
                ctx.stroke(frame, with: .foreground, style: StrokeStyle(lineWidth: 1.2, dash: [2, 2]))
                return
            }
            ctx.stroke(frame, with: .foreground, lineWidth: 1.3)
            var inner = Path()
            switch style {
            case .tian, .mi:
                inner.move(to: CGPoint(x: r.midX, y: r.minY)); inner.addLine(to: CGPoint(x: r.midX, y: r.maxY))
                inner.move(to: CGPoint(x: r.minX, y: r.midY)); inner.addLine(to: CGPoint(x: r.maxX, y: r.midY))
                if style == .mi {
                    inner.move(to: r.origin); inner.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
                    inner.move(to: CGPoint(x: r.maxX, y: r.minY)); inner.addLine(to: CGPoint(x: r.minX, y: r.maxY))
                }
            case .jiugong:
                for k in [1.0 / 3, 2.0 / 3] {
                    inner.move(to: CGPoint(x: r.minX + r.width * k, y: r.minY)); inner.addLine(to: CGPoint(x: r.minX + r.width * k, y: r.maxY))
                    inner.move(to: CGPoint(x: r.minX, y: r.minY + r.height * k)); inner.addLine(to: CGPoint(x: r.maxX, y: r.minY + r.height * k))
                }
            case .huigong:
                inner.addRect(r.insetBy(dx: r.width * 0.19, dy: r.height * 0.19))
            case .none, .grid:
                break
            }
            ctx.stroke(inner, with: .foreground, style: StrokeStyle(lineWidth: 0.8, dash: style == .huigong ? [] : [1.6, 1.2]))
        }
        .frame(width: 18, height: 18)
    }
}

/// A scrap of the paper, flecked with gold where the paper is.
private struct PaperSwatch: View {
    let kind: PaperKind

    var body: some View {
        RoundedRectangle(cornerRadius: 7)
            .fill(kind.tint.color)
            .overlay {
                if kind.flecks > 0 {
                    Canvas { ctx, size in
                        var seed: UInt64 = 7
                        func next() -> CGFloat {
                            seed = seed &* 6364136223846793005 &+ 1442695040888963407
                            return CGFloat(seed >> 33) / CGFloat(UInt32.max >> 1)
                        }
                        for _ in 0..<40 {
                            let r = 0.5 + next() * 1.3
                            ctx.fill(Path(ellipseIn: CGRect(x: next() * size.width, y: next() * size.height, width: r * 2, height: r * 1.4)),
                                     with: .color(Color(red: 0.95, green: 0.8, blue: 0.4).opacity(0.85)))
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(0.15)))
    }
}

private struct PresetCard: View {
    let preset: SheetPreset
    let selected: Bool
    let action: () -> Void
    @State private var image: UIImage?

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                ZStack {
                    if let image {
                        Image(uiImage: image).resizable().aspectRatio(contentMode: .fit)
                            .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                    } else {
                        Rectangle().fill(preset.spec.paper.tint.color)
                            .aspectRatio(preset.spec.widthCM / preset.spec.heightCM, contentMode: .fit)
                    }
                }
                .frame(width: 88, height: 68)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 4)
                Text(localized(preset.name))
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text("\(cm(preset.spec.widthCM))×\(cm(preset.spec.heightCM)) cm")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(8)
            .frame(width: 104, height: 124, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.06)))
            .overlay {
                if selected { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentInk, lineWidth: 2) }
            }
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .task(id: preset.spec) {
            image = SheetPictures.thumbnails.picture(preset.spec, longSide: 240)
        }
    }
}

// MARK: - Changing the sheet on the desk

/// 换纸, from the desk. Paper and guides change the sheet as it is; a new size lays a new,
/// blank sheet, and asks first.
struct ChangeSheetView: View {
    let current: SheetSpec
    /// The sheet as chosen; `resized` says a new blank sheet is to be laid.
    let onDone: (_ spec: SheetSpec, _ resized: Bool) -> Void
    @EnvironmentObject private var pro: ProStore
    @Environment(\.dismiss) private var dismiss
    @State private var spec: SheetSpec
    @State private var confirming = false
    @State private var paywall = false

    init(current: SheetSpec, onDone: @escaping (SheetSpec, Bool) -> Void) {
        self.current = current
        self.onDone = onDone
        _spec = State(initialValue: current)
    }

    private var resized: Bool { spec.widthCM != current.widthCM || spec.heightCM != current.heightCM }

    var body: some View {
        NavigationStack {
            SheetEditor(spec: $spec)
                .safeAreaInset(edge: .bottom) {
                    if resized {
                        Label("尺寸改了：会换一张新纸，纸上的字迹清空。", systemImage: "exclamationmark.triangle")
                            .font(.system(size: 13))
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(Capsule().fill(.regularMaterial))
                            .padding(.bottom, 8)
                    }
                }
                .navigationTitle("换纸")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(resized ? "换新纸" : "完成") {
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                            if spec.decor != current.decor, spec.decor?.needsPro == true, !pro.isPro {
                                paywall = true
                            } else if resized {
                                confirming = true
                            } else {
                                onDone(spec, false)
                            }
                        }
                        .fontWeight(.semibold)
                    }
                }
                .confirmationDialog("换纸会清空当前纸上的字迹", isPresented: $confirming, titleVisibility: .visible) {
                    Button("换新纸", role: .destructive) { onDone(spec, true) }
                    Button("取消", role: .cancel) {}
                }
                .sheet(isPresented: $paywall) { PaywallView(reason: .decor) }
        }
    }
}

extension View {
    /// Sheets holding the sheet editor are as large as the system allows, so the preview has room.
    @ViewBuilder
    func sheetEditorSizing() -> some View {
        if #available(iOS 18, *) {
            presentationSizing(.page)
        } else {
            presentationDetents([.large])
        }
    }
}

// MARK: - 对联

/// Lays out a couplet: how many characters, how large, on what paper. The three sheets are
/// shown hung round a door, as they will be.
struct CoupletEditor: View {
    @Binding var spec: CoupletSpec
    /// On the desk the sheets are already written on: only the paper and guides can change.
    var sizeFixed = false

    var body: some View {
        GeometryReader { geo in
            if geo.size.width >= 700 {
                HStack(spacing: 0) {
                    CoupletPreview(spec: spec)
                    Divider()
                    inspector.frame(width: 384)
                }
            } else {
                VStack(spacing: 0) {
                    CoupletPreview(spec: spec)
                        .frame(height: min(380, max(240, geo.size.height * 0.42)))
                    Divider()
                    inspector
                }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
            }
        }
    }

    private var sizes: String {
        if let side = spec.squareCM { return String(localized: "斗方 \(cm(side))×\(cm(side)) cm") }
        let line = spec.sheet(.upper), banner = spec.sheet(.banner)
        return String(localized: "联 \(cm(line.widthCM))×\(cm(line.heightCM)) · 横批 \(cm(banner.widthCM))×\(cm(banner.heightCM)) cm")
    }

    private var inspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if !sizeFixed { specSection }
                EditorSection(title: "纸质", summary: PaperKind.find(spec.paperID).localizedDetail) {
                    PaperRow(paperID: $spec.paperID)
                }
                decorSection
                EditorSection(title: "字格辅助线") {
                    FlowChips(items: GuideStyle.allCases) { style in
                        EditorChip(title: LocalizedStringKey(style.name), selected: spec.style == style, icon: { GuideIcon(style: style) }) {
                            spec.style = style
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var decorSection: some View {
        DecorSection(decor: $spec.decor, paperID: spec.paperID, sample: spec.sheet(.upper), diamond: spec.single)
    }

    private var specSection: some View {
        EditorSection(title: "对联规格", summary: sizes) {
            // 0 stands for 单字, a 斗方.
            FlowChips(items: [0, 5, 7, 9, 11]) { n in
                if n == 0 {
                    EditorChip(title: "单字", selected: spec.single) { if !spec.single { spec.squareCM = 50 } }
                } else {
                    EditorChip(title: "\(n) 言", selected: !spec.single && spec.chars == n) {
                        spec.squareCM = nil
                        spec.chars = n
                    }
                }
            }
            if let side = spec.squareCM {
                // A 斗方 is laid as the paper comes: only its size is chosen.
                FlowChips(items: CoupletSpec.squareSizes) { size in
                    EditorChip(title: "\(cm(size)) cm", selected: side == size) { spec.squareCM = size }
                }
                Text("斗方斜放成菱形，字正写在中间。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ScrubField(label: "每联", value: Binding(get: { Double(spec.chars) }, set: { spec.chars = Int($0) }),
                               range: Double(CoupletSpec.charsRange.lowerBound)...Double(CoupletSpec.charsRange.upperBound), step: 1, unit: "")
                    ScrubField(label: "横批", value: Binding(get: { Double(spec.bannerChars) }, set: { spec.bannerChars = Int($0) }),
                               range: Double(CoupletSpec.bannerRange.lowerBound)...Double(CoupletSpec.bannerRange.upperBound), step: 1, unit: "")
                    ScrubField(label: "字格", value: $spec.cellCM, range: CoupletSpec.cellRange, step: 1, unit: "cm")
                    ScrubField(label: "字距", value: $spec.gapCM, range: CoupletSpec.gapRange, step: 0.5, unit: "cm")
                }
                Picker("读向", selection: $spec.rightToLeft) {
                    Text("右起（传统）").tag(true)
                    Text("左起").tag(false)
                }
                .pickerStyle(.segmented)
                Text(spec.rightToLeft ? "上联贴在门的右边，横批从右往左读。" : "上联贴在门的左边，横批从左往右读。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// 换纸 for a couplet, from the desk: paper and guides, for all three sheets at once.
struct ChangeCoupletView: View {
    let current: CoupletSpec
    let onDone: (CoupletSpec) -> Void
    @EnvironmentObject private var pro: ProStore
    @Environment(\.dismiss) private var dismiss
    @State private var spec: CoupletSpec
    @State private var paywall = false

    init(current: CoupletSpec, onDone: @escaping (CoupletSpec) -> Void) {
        self.current = current
        self.onDone = onDone
        _spec = State(initialValue: current)
    }

    var body: some View {
        NavigationStack {
            CoupletEditor(spec: $spec, sizeFixed: true)
                .navigationTitle("换纸")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") {
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                            if spec.decor != current.decor, spec.decor?.needsPro == true, !pro.isPro {
                                paywall = true
                            } else {
                                onDone(spec)
                            }
                        }
                        .fontWeight(.semibold)
                    }
                }
                .sheet(isPresented: $paywall) { PaywallView(reason: .decor) }
        }
    }
}

/// The paper swatches in a row.
private struct PaperRow: View {
    @Binding var paperID: String

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(PaperKind.presets) { kind in
                    let selected = kind.id == paperID
                    Button {
                        paperID = kind.id
                    } label: {
                        VStack(spacing: 5) {
                            PaperSwatch(kind: kind)
                                .frame(width: 58, height: 44)
                                .overlay {
                                    if selected {
                                        RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentInk, lineWidth: 2).padding(-4)
                                    }
                                }
                            Text(kind.localizedName)
                                .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                                .lineLimit(1)
                        }
                        .padding(.top, 4)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 4)
        }
    }
}

extension SheetPictures {
    /// One for 横批 and one for the two lines, which are the same blank sheet.
    static let banner = SheetPictures()
    static let line = SheetPictures()
}

/// The three blank sheets hung round a door on the desk.
private struct CoupletPreview: View {
    let spec: CoupletSpec
    @Environment(\.displayScale) private var displayScale
    @State private var banner: UIImage?
    @State private var line: UIImage?

    private struct Key: Equatable {
        var spec: CoupletSpec
        var side: Int
    }

    var body: some View {
        if spec.single { doufang } else { hung }
    }

    /// A 斗方 alone, stood on its corner.
    private var doufang: some View {
        GeometryReader { geo in
            let sheet = spec.sheet(.upper)
            // The diamond's diagonal is the sheet's side times √2; it is shown that wide.
            let box = max(40, min(geo.size.width, geo.size.height) - 2 * 56)
            let side = min(1400, max(240, Int((box * displayScale / 160).rounded(.up)) * 160))
            ZStack {
                WoodSurface()
                Group {
                    if let image = line {
                        Image(uiImage: image).resizable().interpolation(.high)
                    } else {
                        PaperOutline(diamond: true).fill(PaperKind.find(spec.paperID).tint.color)
                    }
                }
                .frame(width: box, height: box)
                .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
                Measure(text: String(localized: "斗方  \(cm(sheet.widthCM)) × \(cm(sheet.heightCM)) cm"))
                    .fixedSize()
                    .position(x: geo.size.width / 2, y: geo.size.height / 2 + box / 2 + 18)
            }
            .clipped()
            .task(id: Key(spec: spec, side: side)) {
                line = SheetPictures.line.picture(sheet, decor: spec.decor, diamond: true, longSide: side)
            }
            .accessibilityElement()
            .accessibilityLabel("斗方预览")
            .accessibilityValue(String(localized: "\(cm(sheet.widthCM)) × \(cm(sheet.heightCM)) cm"))
        }
    }

    private var hung: some View {
        GeometryReader { geo in
            let hanging = CoupletHanging(spec)
            let pad: CGFloat = 44
            let scale = max(0.05, min((geo.size.width - 2 * pad) / hanging.size.width, (geo.size.height - 2 * pad) / hanging.size.height))
            let origin = CGPoint(x: (geo.size.width - hanging.size.width * scale) / 2, y: (geo.size.height - hanging.size.height * scale) / 2)
            let side = min(1400, max(240, Int((max(spec.sheet(.upper).heightCM, spec.sheet(.banner).widthCM) * scale * displayScale / 160).rounded(.up)) * 160))
            ZStack(alignment: .topLeading) {
                WoodSurface()
                ForEach(hanging.places, id: \.role) { place in
                    let r = CGRect(x: origin.x + place.rect.minX * scale, y: origin.y + place.rect.minY * scale,
                                   width: place.rect.width * scale, height: place.rect.height * scale)
                    Group {
                        if let image = place.role == .banner ? banner : line {
                            Image(uiImage: image).resizable().interpolation(.high)
                        } else {
                            Rectangle().fill(PaperKind.find(spec.paperID).tint.color)
                        }
                    }
                    .frame(width: r.width, height: r.height)
                    .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                    .position(x: r.midX, y: r.midY)
                    let sheet = spec.sheet(place.role)
                    // Under the two lines the sizes only fit where the doorway is wide.
                    let roomy = place.role == .banner || hanging.door.width * scale > 230
                    // The two lines' labels stand out from the doorway, each from its own sheet's inner edge.
                    let onLeft = place.role != .banner && r.midX < origin.x + hanging.size.width * scale / 2
                    Measure(text: roomy ? "\(place.role.localizedName)  \(cm(sheet.widthCM)) × \(cm(sheet.heightCM)) cm" : place.role.localizedName)
                        .fixedSize()
                        .frame(width: 0, alignment: place.role == .banner ? .center : onLeft ? .trailing : .leading)
                        .position(x: place.role == .banner ? r.midX : onLeft ? r.maxX - 2 : r.minX + 2,
                                  y: place.role == .banner ? r.minY - 16 : r.maxY + 16)
                }
            }
            .clipped()
            .task(id: Key(spec: spec, side: side)) {
                banner = SheetPictures.banner.picture(spec.sheet(.banner), decor: spec.decor, longSide: side)
                line = SheetPictures.line.picture(spec.sheet(.upper), decor: spec.decor, longSide: side)
            }
            .accessibilityElement()
            .accessibilityLabel("对联预览")
            .accessibilityValue(sizes(spec))
        }
    }

    private func sizes(_ spec: CoupletSpec) -> String {
        let line = spec.sheet(.upper), banner = spec.sheet(.banner)
        return String(localized: "联 \(cm(line.widthCM))×\(cm(line.heightCM)) · 横批 \(cm(banner.widthCM))×\(cm(banner.heightCM)) cm")
    }
}


/// 装饰: a whole look in one tap, or a colour and a piece for each place, mixed freely.
private struct DecorSection: View {
    @Binding var decor: Decor?
    let paperID: String
    /// The sheet the looks are shown on.
    let sample: SheetSpec
    var diamond = false
    var startsOpen = true

    private var value: Decor { decor ?? Decor() }
    private func set(_ change: (inout Decor) -> Void) {
        var d = value
        change(&d)
        decor = d.isEmpty ? nil : d
    }

    private var summary: String {
        guard let decor, !decor.isEmpty else { return String(localized: "无") }
        if let style = DecorStyle.all.first(where: { $0.decor == decor }) { return style.localizedName }
        return DecorSlot.allCases.compactMap { decor[$0].flatMap(DecorAsset.find)?.localizedName }.joined(separator: "、")
    }

    var body: some View {
        EditorSection(title: "装饰", summary: summary, startsOpen: startsOpen) {
            HStack(spacing: 6) {
                ForEach(DecorTone.allCases) { tone in
                    EditorChip(title: LocalizedStringKey(tone.name), selected: value.tone == tone, icon: {
                        Circle().fill(Color(tone.color)).frame(width: 14, height: 14)
                            .overlay(Circle().strokeBorder(.primary.opacity(0.2), lineWidth: 0.5))
                    }) {
                        set { $0.tone = tone }
                    }
                }
            }
            row("款式") {
                DecorStyleTile(style: nil, sample: sample, diamond: diamond, paperID: paperID, selected: decor == nil) { decor = nil }
                ForEach(DecorStyle.all) { style in
                    DecorStyleTile(style: style, sample: sample, diamond: diamond, paperID: paperID,
                                   selected: decor == style.decor) { decor = style.decor }
                }
            }
            ForEach(DecorSlot.allCases) { slot in
                row(LocalizedStringKey(slot.name)) {
                    DecorTile(asset: nil, slot: slot, tone: value.tone, paperID: paperID,
                              selected: value[slot] == nil) { set { $0[slot] = nil } }
                    // A 斗方 has no ends to dress, only a foot for the year's mark.
                    ForEach(DecorAsset.for(slot).filter { !diamond || slot != .ends || $0.mark }) { asset in
                        DecorTile(asset: asset, slot: slot, tone: value.tone, paperID: paperID,
                                  selected: value[slot] == asset.id) { set { $0[slot] = asset.id } }
                    }
                }
            }
        }
    }

    private func row<Tiles: View>(_ title: LocalizedStringKey, @ViewBuilder tiles: () -> Tiles) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .bottom, spacing: 8) { tiles() }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 4)
            }
        }
    }
}

/// A whole look, shown on the sheet it would go on; nil for none.
private struct DecorStyleTile: View {
    let style: DecorStyle?
    let sample: SheetSpec
    var diamond = false
    let paperID: String
    let selected: Bool
    let action: () -> Void
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    /// The sheet shown: a long line cut down to three characters, so the look can be seen.
    private var shown: SheetSpec {
        var spec = sample
        let g = spec.guide
        if spec.heightCM > spec.widthCM * 2.6, g.rows > 3 {
            spec.heightCM = spec.heightCM * (3 / Double(g.rows)) + spec.widthCM * 0.3
            spec.guide.rows = 3
        } else if spec.widthCM > spec.heightCM * 2.6, g.cols > 3 {
            spec.widthCM = spec.widthCM * (3 / Double(g.cols)) + spec.heightCM * 0.3
            spec.guide.cols = 3
        }
        return spec
    }

    private var tileSize: CGSize {
        let s = shown
        let k = min(110 / s.heightCM, 90 / s.widthCM)
        return CGSize(width: s.widthCM * k, height: s.heightCM * k)
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                ZStack {
                    PaperKind.find(paperID).tint.color
                    if style == nil {
                        Image(systemName: "nosign").font(.system(size: 18)).foregroundStyle(.secondary)
                    } else if let image {
                        Image(uiImage: image).resizable().interpolation(.high)
                    }
                }
                .frame(width: tileSize.width, height: tileSize.height)
                .clipShape(PaperOutline(diamond: diamond))
                .frame(height: 110)
                .overlay(alignment: .topTrailing) {
                    if style?.pro == true {
                        Text(verbatim: "Pro")
                            .font(.system(size: 8, weight: .bold))
                            .padding(.horizontal, 3).padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentInk))
                            .foregroundStyle(.white)
                            .padding(2)
                    }
                }
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 9).strokeBorder(Color.accentInk, lineWidth: 2)
                            .frame(width: tileSize.width + 6, height: tileSize.height + 6)
                    }
                }
                Text(style?.localizedName ?? String(localized: "无"))
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .frame(width: 96)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .task(id: TileKey(style: style?.id, spec: shown, diamond: diamond)) {
            guard let style else { image = nil; return }
            let s = shown
            image = DecorPainter.image(style.decor, widthCM: s.widthCM, heightCM: s.heightCM,
                                       layout: s.guide.layout(widthCM: s.widthCM, heightCM: s.heightCM),
                                       longSide: Int(110 * displayScale), diamond: diamond)
        }
    }

    private struct TileKey: Equatable {
        var style: String?
        var spec: SheetSpec
        var diamond: Bool
    }
}

/// A sheet's outline in a picker: a rounded rectangle, or a 斗方 stood on its corner.
struct PaperOutline: Shape {
    var diamond = false
    func path(in rect: CGRect) -> Path {
        guard diamond else { return RoundedRectangle(cornerRadius: 6).path(in: rect) }
        var p = Path()
        p.move(to: CGPoint(x: rect.midX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
        p.closeSubpath()
        return p
    }
}

private struct DecorTile: View {
    let asset: DecorAsset?
    let slot: DecorSlot
    let tone: DecorTone
    let paperID: String
    let selected: Bool
    let action: () -> Void
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    private struct Key: Equatable {
        var id: String?
        var tone: DecorTone
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                ZStack {
                    PaperKind.find(paperID).tint.color
                    if asset == nil {
                        Image(systemName: "nosign").font(.system(size: 18)).foregroundStyle(.secondary)
                    } else if let image {
                        Image(uiImage: image).resizable().interpolation(.high)
                    }
                }
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .topTrailing) {
                    if asset?.pro == true {
                        Text(verbatim: "Pro")
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 4).padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.accentInk))
                            .foregroundStyle(.white)
                            .padding(3)
                    }
                }
                .overlay {
                    if selected { RoundedRectangle(cornerRadius: 11).strokeBorder(Color.accentInk, lineWidth: 2).padding(-3) }
                }
                Text(asset?.localizedName ?? String(localized: "无"))
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .frame(width: 70)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .task(id: Key(id: asset?.id, tone: tone)) {
            guard let asset else { image = nil; return }
            var decor = Decor(tone: tone)
            decor[slot] = asset.id
            // A small square sheet with one cell in the middle: 字底 fill it, the rest show at
            // a size that reads.
            let cm = slot == .cell ? 12.0 : slot == .ground ? 18.0 : 9.0
            let guide = GuideConfig(style: .none, rows: 1, cols: 1, margin: 0.08, fit: .square, autoRows: false)
            image = DecorPainter.image(decor, widthCM: cm, heightCM: cm, layout: guide.layout(widthCM: cm, heightCM: cm),
                                       longSide: Int(64 * displayScale))
        }
    }
}
