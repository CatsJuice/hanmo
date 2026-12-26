import Combine
import SwiftUI

/// The welcome's second page: one sheet with a single guide cell on it, to write one character
/// in and press a seal beside, and under it the few things of the desk that are its own: the
/// inkstone to dip the brush in and the bowl of water to rinse it, and, with the seal in the
/// hand, the dish of paste to pat it on and its face to see how the paste has taken. The page
/// says what to do next. The sheet is shaped to the screen, with room left round it, and
/// sized so that the largest brush writes one character in its cell.
struct OnboardingTrial: View {
    /// The screen's safe area: the welcome this page stands in runs under all of it.
    let safe: EdgeInsets
    let next: () -> Void

    @EnvironmentObject private var store: ArtworkStore
    @StateObject private var canvas = CanvasController()
    @StateObject private var hand = SealHand(trial: true)
    @State private var brush = OnboardingTrial.fresh()
    /// How much ink the brush holds, as far as the page needs to know: for the brush's picture
    /// and for what the page says.
    @StateObject private var meter = LoadMeter()
    @State private var waterEpoch = 0
    @State private var paper = PaperKind.presets[0]
    @State private var sealing = false
    /// Where the sheet may lie, in the window: what the words above and the tools below leave.
    @State private var slot = CGRect.zero
    @State private var canvasFrame = CGRect.zero
    /// The sheet as it was laid, for keeping what is written on it.
    @State private var sheet: SheetSpec?
    /// The size the sheet was last laid for.
    @State private var laid = CGSize.zero
    /// The stone itself lies on the dock, in place of its picture.
    @State private var stoneOut = false

    /// 斗笔, at its own size: the sheet is sized to it, so that it looks in the inkstone as it
    /// does on the desk.
    private static let kind = BrushKind.presets[3]
    private static let ink = InkSettings()
    private static let ground = Color(red: 0.925, green: 0.92, blue: 0.905)
    private let reading = Timer.publish(every: 0.12, on: .main, in: .common).autoconnect()

    /// A dry brush, and ink in the stone for it.
    private static func fresh() -> BrushState {
        let brush = BrushState()
        brush.kind = kind
        brush.pigment = ink.pigment
        brush.poolPigment = ink.pigment
        return brush
    }

    var body: some View {
        GeometryReader { geo in
            // A phone on its side has no height to stack things in: they go down the right.
            // So they do on the inside of a Duo, wider than it is tall and not much taller:
            // stacked there, the sheet is small between them with the screen empty either side.
            let beside = geo.size.height < 700 && geo.size.width > geo.size.height
            // The column they go down: wider where the screen has the width to spare.
            let side: CGFloat = geo.size.width >= 800 ? 340 : 270
            ZStack {
                Self.ground
                PaperCanvas(controller: canvas, brush: brush, insets: insets)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { canvasFrame = $0 }
                Group {
                    if beside {
                        HStack(spacing: 0) {
                            sheetSlot
                            VStack(spacing: 14) {
                                words
                                papers(width: side)
                                dock(width: side, stacked: true)
                                proceed
                            }
                            .frame(width: side)
                            .padding(.trailing, max(safe.trailing, 16))
                            .padding(.vertical, 12)
                        }
                    } else {
                        VStack(spacing: 0) {
                            words
                                // Under the marks of how far through the welcome this is.
                                .padding(.top, max(safe.top, 20) + 40)
                                .padding(.horizontal, 60)
                            sheetSlot
                            papers(width: geo.size.width)
                            dock(width: geo.size.width, stacked: false).padding(.top, 14)
                            proceed
                                .padding(.top, 16)
                                .padding(.bottom, max(safe.bottom, 20) + 8)
                        }
                    }
                }
                .overlay(alignment: .topLeading) {
                    again(named: geo.size.width >= 500)
                        .padding(.leading, max(safe.leading, 8) + 8)
                        .padding(.top, max(safe.top, 20) + 12)
                }
            }
        }
        .ignoresSafeArea()
        .task {
            lay()
            // The stone comes to lie on the dock once the page has come up under it: it is
            // drawn over the whole window, and takes no part in the page's fading in.
            try? await Task.sleep(for: .seconds(0.7))
            stoneOut = SealArt.solid
        }
        .onChanged(of: slot) { _ in lay() }
        .onChanged(of: paper) { canvas.setPaper($0) }
        .onChanged(of: sealing) { canvas.setSeal($0 ? hand : nil) }
        .onReceive(reading) { _ in
            let load = Double(brush.load)
            if abs(load - meter.value) > 0.004 { meter.value = load }
        }
    }

    /// There is ink on the brush to write with.
    private var inked: Bool { meter.value > 0.02 }

    // MARK: Pieces

    private var words: some View {
        VStack(spacing: 6) {
            Text("写一个字试试")
                .font(.system(size: 22, weight: .semibold, design: .serif))
                .foregroundStyle(OnboardingView.ink)
            // What to do next: dip, then write; with the seal, what the seal's own hand says.
            ZStack {
                if sealing {
                    SealTipView(hand: hand)
                } else {
                    // Once something is written, how to take it back.
                    Text(canvas.canUndo ? "试试双指点按撤销" : inked ? "用手指或 Apple Pencil，在格子里写" : "先把笔伸进砚台里蘸墨")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .id(canvas.canUndo ? 2 : inked ? 1 : 0)
                        .transition(.opacity)
                }
            }
            .frame(minHeight: 30)
        }
        .multilineTextAlignment(.center)
        .animation(.easeOut(duration: 0.2), value: sealing)
        .animation(.easeOut(duration: 0.2), value: inked)
        .animation(.easeOut(duration: 0.2), value: canvas.canUndo)
    }

    /// The room the sheet is fitted into; the canvas itself lies under the whole page.
    private var sheetSlot: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { slot = $0 }
            .allowsHitTesting(false)
    }

    /// The papers, to change the sheet for another at a touch.
    private func papers(width: CGFloat) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(PaperKind.presets) { kind in
                    let on = kind.id == paper.id
                    Button {
                        paper = kind
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(kind.tint.color)
                                .overlay(Circle().strokeBorder(.black.opacity(0.15), lineWidth: 0.5))
                                .frame(width: 14, height: 14)
                            Text(kind.localizedName)
                                .font(.system(size: 13, weight: on ? .semibold : .regular))
                                .foregroundStyle(on ? OnboardingView.ink : Color.black.opacity(0.55))
                                .fixedSize()
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .background(Capsule().fill(Color.white.opacity(on ? 1 : 0)))
                        .overlay(Capsule().strokeBorder(.black.opacity(on ? 0.14 : 0.08), lineWidth: 1))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.horizontal, 16)
            // In the middle where they all fit, scrolled where they do not.
            .frame(minWidth: width)
        }
        .frame(width: width)
        .animation(.easeOut(duration: 0.15), value: paper.id)
    }

    /// The inkstone and the water, or with the seal in the hand its paste and its face; and
    /// the brush and the seal themselves, whichever is touched being the one in the hand.
    private func dock(width: CGFloat, stacked: Bool) -> some View {
        // Down the side of a screen with room to spare, the inside of a Duo, they are as large
        // as the column lets them be; on a phone on its side, small enough to leave it height.
        let roomy = stacked && width > 300
        let bowl = stacked ? min(roomy ? 150 : 96, (width - 16 - 10) / 2) : min(124, (width - 24 - 12 - 124 - 20) / 2)
        let high = stacked ? (roomy ? 66 : 48) : (bowl - 6) / 2
        // Side by side under the bowls, each tool has half the dock; one over the other, its own width.
        let wide = roomy ? (width - 16 - 6) / 2 : 124
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            HStack(spacing: 10) {
                ZStack {
                    if sealing {
                        SealDish(hand: hand)
                    } else {
                        InkstoneCanvas(brush: brush, ink: Self.ink, brushKind: Self.kind)
                    }
                }
                .frame(width: bowl, height: bowl)
                ZStack {
                    if sealing {
                        SealFaceView(hand: hand)
                    } else {
                        InkstoneCanvas(brush: brush, ink: Self.ink, brushKind: Self.kind, water: true, epoch: waterEpoch)
                    }
                }
                .frame(width: bowl, height: bowl)
            }
            tools(high: high, wide: wide, stacked: stacked)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(.white))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.black.opacity(0.06), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.12), radius: 14, y: 6)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { dockFrame = $0 }
        .onChanged(of: stoneOut) { _ in say() }
        .onChanged(of: rest) { _ in say() }
        .onChanged(of: dockFrame) { _ in say() }
    }
    @State private var rest = CGRect.zero
    @State private var dockFrame = CGRect.zero

    /// Tells the canvas where the stone lies, which it draws there and flies to the sheet; or,
    /// while its picture stands in for it, that there is nowhere for it to show.
    private func say() {
        guard stoneOut, rest.width > 1, dockFrame.width > 1 else {
            canvas.setSealDock(.zero)
            canvas.setDeskUp(false)
            return
        }
        // The canvas makes the stone only for a desk that is up: this page is its desk.
        canvas.setDeskUp(true)
        canvas.setSealDock(dockFrame)
        canvas.setSealRest(rest)
    }

    private func tools(high: CGFloat, wide: CGFloat, stacked: Bool) -> some View {
        let layout = stacked ? AnyLayout(HStackLayout(spacing: 6)) : AnyLayout(VStackLayout(spacing: 6))
        return layout {
            tool(on: !sealing, high: high, wide: wide, label: "毛笔 \(Self.kind.localizedName)") { sealing = false } picture: {
                let scale = min(0.8, (high - 12) / BrushHead.metrics(Self.kind).diameter)
                let m = BrushHead.metrics(Self.kind, scale: scale)
                // Its handle runs on past the end of its place, as the desk's brushes do.
                BrushHead(kind: Self.kind, ink: Self.ink.color.rgb.color, load: meter.value, scale: scale)
                    .frame(width: wide - 12, height: m.diameter + 8)
                    .shadow(color: .black.opacity(0.35), radius: 3, x: 2, y: 4)
                    .frame(width: wide, alignment: .trailing)
            }
            tool(on: sealing, high: high, wide: wide, label: "印章") { sealing = true } picture: {
                let tall = min(SealStone.metrics(scale: 0.8).thickness * 1.24, high - 14)
                let wide = tall * (SealArt.side.map { $0.size.width / max($0.size.height, 1) } ?? 2.27)
                SealStone(scale: tall / 1.24 / SealStone.metrics().thickness)
                    .frame(width: wide, height: tall)
                    .opacity(stoneOut ? 0 : 1)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rest = $0 }
                    .shadow(color: .black.opacity(0.35), radius: 3, x: 2, y: 4)
            }
        }
    }

    private func tool<Picture: View>(on: Bool, high: CGFloat, wide: CGFloat, label: LocalizedStringKey, action: @escaping () -> Void,
                                     @ViewBuilder picture: () -> Picture) -> some View {
        Button(action: action) {
            picture()
                .frame(width: wide, height: high)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.black.opacity(on ? 0.07 : 0)))
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
        .animation(.easeOut(duration: 0.15), value: on)
    }

    private var proceed: some View {
        Button(action: leave) {
            Text("继续")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(minWidth: 220, minHeight: 54)
                .background(Capsule().fill(OnboardingView.ink))
        }
        .buttonStyle(.plain)
    }

    /// Clears the sheet at once, for another go: the same sheet laid again bare, with
    /// nothing of the desk's throwing away of the old one.
    private func again(named: Bool) -> some View {
        Button {
            lay(again: true)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "trash")
                    .font(.system(size: 13, weight: .medium))
                // Beside the title on a narrow screen there is room for the picture alone.
                if named {
                    Text("清除")
                        .font(.system(size: 14, weight: .medium))
                }
            }
            .foregroundStyle(Color.black.opacity(canvas.canUndo ? 0.75 : 0.3))
            .padding(.horizontal, named ? 12 : 0)
            .frame(minWidth: 34, minHeight: 34)
            .background(Capsule().fill(Color.white.opacity(canvas.canUndo ? 1 : 0.5)))
            .overlay(Capsule().strokeBorder(.black.opacity(0.1), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!canvas.canUndo)
        .accessibilityLabel("清除")
    }

    private func leave() {
        // The stone is drawn over the window: its picture takes its place for the page to go.
        stoneOut = false
        canvas.setSeal(nil)
        keep()
        next()
    }

    /// What was written or sealed here becomes the first work in the library, on the sheet it
    /// was written on. A sheet left blank is not kept.
    private func keep() {
        guard canvas.canUndo, var spec = sheet, let export = canvas.export() else { return }
        spec.paperID = paper.id
        var work = store.create(title: String(localized: "未命名 \(store.works.count + 1)"), spec: spec)
        work.inkWidth = export.width
        work.inkHeight = export.height
        store.saveInk(export.ink, fine: export.fine, recording: export.recording, thumbnail: export.thumbnail, for: work)
    }

    // MARK: The sheet

    /// The sheet's room less the space left round it: the sheet does not fill the screen.
    private var room: CGRect {
        slot.insetBy(dx: max(12, slot.width * 0.12), dy: max(8, slot.height * 0.04))
    }

    /// What covers the canvas round the sheet's room.
    private var insets: EdgeInsets {
        guard slot.width > 1, canvasFrame.width > 1 else { return EdgeInsets() }
        let slot = room
        return EdgeInsets(top: max(0, slot.minY - canvasFrame.minY), leading: max(0, slot.minX - canvasFrame.minX),
                          bottom: max(0, canvasFrame.maxY - slot.maxY), trailing: max(0, canvasFrame.maxX - slot.maxX))
    }

    /// Lays a sheet in the shape of its room, with one square cell in the middle of it, and
    /// sizes the brush and the seal to that cell. A sheet already written on is left as it is
    /// when the screen turns.
    private func lay(again: Bool = false) {
        guard canvas.view != nil, slot.width > 80, slot.height > 80, again || slot.size != laid else { return }
        if !again, laid != .zero, canvas.canUndo { return }
        laid = slot.size
        // The canvas keeps the sheet 16 clear of its room's edges. Nearly square, whatever
        // the room: the one cell is square, and paper far past it either way is paper wasted.
        let room = room
        let aspect = min(1.25, max(0.8, Double((room.width - 32) / max(1, room.height - 32))))
        let guide = GuideConfig(style: .mi, rows: 1, cols: 1, margin: 0.09, fit: .square)
        // The cell is five of the brush's full widths across: a finger writes at about half
        // that width, strokes a tenth of the cell. The seal prints as large as the brush is wide.
        let short = Self.kind.widthCM * 5 / (1 - 2 * guide.margin)
        // To the millimetre, as a sheet's size is shown and kept.
        let width = aspect >= 1 ? (short * aspect * 10).rounded() / 10 : (short * 10).rounded() / 10
        let height = aspect >= 1 ? (short * 10).rounded() / 10 : (short / aspect * 10).rounded() / 10
        hand.sizeCM = Self.kind.widthCM
        canvas.setPaper(paper)
        canvas.setGuide(guide)
        canvas.setEvaporation(Self.ink.evaporation)
        canvas.layOut(widthCM: width, heightCM: height, ink: nil)
        sheet = SheetSpec(paperID: paper.id, widthCM: width, heightCM: height, guide: guide)
        if sealing { canvas.setSeal(hand) }
    }
}
