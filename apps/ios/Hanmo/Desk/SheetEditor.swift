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

    private init(cached: Bool = false) {
        self.cached = cached
    }

    /// The sheet with its guides, `longSide` pixels along its longer side.
    func picture(_ spec: SheetSpec, longSide: Int) -> UIImage? {
        if cached, let kept = cache[spec] { return kept }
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
        let image = renderer.image(maxSide: longSide)
        if cached, let image { cache[spec] = image }
        return image
    }
}

// MARK: - The editor

/// 铺一张纸: the sheet drawn large on the desk, and everything about it beside. Used to lay a
/// new sheet from the gallery and to change the sheet on the desk.
struct SheetEditor: View {
    @Binding var spec: SheetSpec
    @EnvironmentObject private var store: ArtworkStore
    /// Width over height while 锁定比例 is on.
    @State private var ratio: Double?
    @State private var naming = false
    @State private var newName = ""
    @State private var renaming: SheetPreset?
    @State private var renamed = ""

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
                        newName = ""
                        naming = true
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
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(PaperKind.presets) { kind in
                        let selected = kind.id == spec.paperID
                        Button {
                            spec.paperID = kind.id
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
        self.init(paperID: work.paperID, widthCM: work.widthCM, heightCM: work.heightCM, guide: work.guide)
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

private struct EditorSection<Content: View>: View {
    let title: LocalizedStringKey
    var summary: String = ""
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.system(size: 14, weight: .semibold, design: .serif))
                Spacer(minLength: 8)
                Text(summary)
                    .font(.system(size: 12.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            content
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
        .onChange(of: value) { _, new in if !focused { text = show(new) } }
        .onChange(of: focused) { _, now in if !now { commit() } }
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
    @Environment(\.dismiss) private var dismiss
    @State private var spec: SheetSpec
    @State private var confirming = false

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
                            if resized { confirming = true } else { onDone(spec, false) }
                        }
                        .fontWeight(.semibold)
                    }
                }
                .confirmationDialog("换纸会清空当前纸上的字迹", isPresented: $confirming, titleVisibility: .visible) {
                    Button("换新纸", role: .destructive) { onDone(spec, true) }
                    Button("取消", role: .cancel) {}
                }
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
