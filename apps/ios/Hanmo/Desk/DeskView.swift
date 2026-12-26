import SwiftUI

/// The writing desk seen from above: felt and paper on the left, the four treasures on the right.
struct DeskView: View {
    @EnvironmentObject private var store: ArtworkStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State var artwork: Artwork
    /// The desk has faded in and is all there, and not yet on its way out.
    var shown = true
    /// Where the canvas sits on screen, for the zoom out of and back into the gallery.
    /// Also the width over the height of the sheet now on the desk: the dock stands where that
    /// leaves the sheet most room, so where the canvas is goes with the sheet's shape.
    var onCanvasFrame: (CGRect, CGFloat) -> Void = { _, _ in }
    /// The work's ink is on the sheet: the desk is as it was left.
    var onLaid: () -> Void = {}
    let onClose: () -> Void

    @StateObject private var session = DeskSession()
    @CurrentDesk private var desk
    @Environment(\.horizontalSizeClass) private var sizeClass
    @StateObject private var canvas = CanvasController()

    private enum Panel: Identifiable {
        case brush, ink, paper, desk, pen, share, eraser, copybook, effects, seal
        var id: Self { self }
    }
    @State private var panel: Panel?
    /// 印章: a seal is in the hand, and the paste box, its face and its size stand on the dock
    /// where the inkstone, the water bowl and the gauge were.
    @State private var sealing = false
    @StateObject private var sealHand = SealHand()
    /// 制印: the sheet a seal of one's own is cut on.
    @State private var makingSeal = false
    @State private var wantsSealMaker = false
    @State private var shareAnchor = ShareAnchor.Box()
    /// The work's ink has been read and put on the sheet.
    @State private var laid = false
    @State private var inkDirty = false
    @State private var metaDirty = false
    @State private var thumbDirty = false
    @State private var saveTask: Task<Void, Never>?
    @State private var confirmingClear = false
    /// Asking before a sample goes back to how it came, and then putting it back.
    @State private var confirmingReset = false
    @State private var resetting = false
    /// The writing being played back over the desk.
    @State private var replay: InkRecording?
    /// The old sheet being thrown away and the new one unrolled; the live sheet hides meanwhile.
    @State private var swap: PaperSwap?
    @State private var sheetHidden = false
    /// Sheet layout/clear work deferred because the app entered background mid-transition.
    @State private var deferredSheetAction: (() -> Void)?

    private var canUseGPU: Bool {
        scenePhase != .background && GPULifecycle.isAllowed && canvas.canUseGPU
    }
    /// The "dip the brush" notice, shown for a while after the pen writes with a dry brush.
    @State private var dryShown = false
    @State private var dryTask: Task<Void, Never>?
    /// Where the dock lies on screen, for the basket to stand on in portrait.
    @State private var dockFrame: CGRect = .zero
    /// The radii of the screen's (or the window's) corners, once read: the dock's corners run
    /// concentric with the nearest of them, its margin in.
    @State private var screenCorners: ScreenCorners?
    /// The dock's corners, each concentric with the screen corner nearest to it.
    private var dockRadii: RectangleCornerRadii? { screenCorners?.radii(for: dockFrame) }
    @State private var canvasFrame: CGRect = .zero
    /// Where the sheet lies at rest, on screen: the canvas less what covers it.
    private var restFrame: CGRect {
        let i = sheetInsets
        return CGRect(x: canvasFrame.minX + i.leading, y: canvasFrame.minY + i.top,
                      width: max(1, canvasFrame.width - i.leading - i.trailing),
                      height: max(1, canvasFrame.height - i.top - i.bottom))
    }
    /// What the bars cover of the desk: the top bar, and on an iPhone Duo the column down the
    /// right that holds the status bar.
    @State private var bars = EdgeInsets()
    /// How much of the top the dock keeps clear of at rest: all the bar, none where the desk draws
    /// its own buttons. The dock is laid over the bar, so the bar does not take its touches.
    private var topClearance: CGFloat { ownBar ? 0 : bars.top }
    /// A phone screen with the system's column down the right, as both screens of an iPhone Duo
    /// have but for the inside held upright: there the desk has no bar of the system's. The
    /// canvas runs under the column; back, undo and redo stand in it, below the status bar, and
    /// the other buttons along the top, in the middle.
    private var ownBar: Bool { Device.isPhone && !tall && bars.trailing > 0 }
    /// How far down the column its buttons start, below the status bar: the outside screen has
    /// the camera above it as well.
    /// Where the desk's own buttons along the top end: 10 down, 44 tall.
    private static let topButtonsBottom: CGFloat = 54
    private var columnTop: CGFloat { deskSize.width > deskSize.height ? 120 : 170 }

    private var sheetAspect: CGFloat { CGFloat(artwork.widthCM / max(artwork.heightCM, 0.01)) }

    private var inkColor: Color { session.ink.color.rgb.color }

    /// What the canvas rubs out with, nil while writing. Whole cells need guides on the sheet.
    private var rubber: Rubber? {
        guard session.erasing else { return nil }
        return session.eraserMode == .cell && artwork.guide.style != .none ? .cell : .free(diameterCM: session.eraserSize)
    }

    /// 特效：雪, how big it falls, nil when it does not. It holds off while the writing is
    /// played back over the desk, where nobody would see it.
    private var snow: Double? { replay == nil ? artwork.snow?.size : nil }

    private var compact: Bool { sizeClass == .compact }

    /// The size of the whole desk, bars and all.
    @State private var deskSize: CGSize = .zero
    /// The inside of an iPhone Duo held upright: the sheet above, and below it one big dock with
    /// every button the bar would hold.
    private var tall: Bool { Device.isPhone && !compact && deskSize.height > deskSize.width }
    /// The hinge part way open.
    @State private var hingeBent = false
    /// The Duo upright and bent at the hinge, which runs across the middle of the screen: the
    /// sheet keeps to the half above the crease and the dock takes the whole half below it.
    private var folded: Bool { tall && hingeBent }
    /// The space kept clear on either side of the crease.
    private static let creaseGap: CGFloat = 22

    var body: some View {
        NavigationStack {
            deskLayout
                .background { WoodSurface().ignoresSafeArea() }
                // Where the bars are, which the layout itself runs under.
                .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { bars = $0 }
                .background {
                    if compact && !ownBar {
                        // The share sheet needs a view on screen to come from; the button may be
                        // in the overflow menu.
                        ShareAnchor(anchor: shareAnchor)
                            .popover(isPresented: panelBinding(.share)) { sharePanel }
                        Color.clear.popover(isPresented: panelBinding(.copybook)) { copybookPanel }
                        Color.clear.popover(isPresented: panelBinding(.desk)) { DeskPanel().panelBackground() }
                        Color.clear.popover(isPresented: panelBinding(.pen)) { PenPanel(session: session).panelBackground() }
                        Color.clear.popover(isPresented: panelBinding(.effects)) { EffectsPanel(session: session, snow: $artwork.snow, preview: { canvas.setSnow($0) }).panelBackground() }
                        Color.clear.modifier(clearConfirmation)
                        Color.clear.modifier(resetConfirmation)
                    }
                }
                // The desk runs on under the bar.
                .toolbarBackground(.hidden, for: .navigationBar)
                .toolbar(ownBar ? .hidden : .automatic, for: .navigationBar)
                .navigationTitle($artwork.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbarRole(.editor)
                .toolbarTitleMenu {
                    // Only a sample has a menu here; any other work's title is renamed at a tap, as before.
                    if store.isSample(artwork) {
                        RenameButton()
                        Button(role: .destructive) { confirmingReset = true } label: {
                            Label("恢复范例", systemImage: "arrow.counterclockwise")
                        }
                    }
                }
                .toolbar { toolbar }
                .tint(desk.textColor)
                .environment(\.colorScheme, desk.isLight ? .light : .dark)
        }
        .overlay { dockLayer }
        .overlay { if resetting { resetCover } }
        .overlay(alignment: .top) {
            coupletSwitcher
                .padding(.top, (ownBar ? Self.topButtonsBottom : bars.top) + 6)
                .ignoresSafeArea()
        }
        .overlay {
            if ownBar {
                ZStack(alignment: .topTrailing) {
                    Color.clear.allowsHitTesting(false)
                    // Under the status bar's time and signal, which stand 48 in from the screen's
                    // edge, not in the middle of the column: as the system's own bar put them.
                    columnButtons
                        .padding(.trailing, 24)
                        .padding(.top, columnTop)
                }
                .ignoresSafeArea()
            }
        }
        .task { await lay() }
        .onChanged(of: artwork.paperID) { _ in
            canvas.setPaper(artwork.paper)
            markMetaDirty(thumbnail: true)
        }
        .onChanged(of: artwork.guide) { guide in
            canvas.setGuide(guide)
            if artwork.printedDecor != nil { setDecor() }
            markMetaDirty(thumbnail: true)
        }
        .onChanged(of: artwork.printedDecor) { _ in
            setDecor()
            markMetaDirty(thumbnail: true)
        }
        .onChanged(of: artwork.title) { _ in markMetaDirty() }
        .onChanged(of: artwork.copybook) { copybook in
            canvas.setCopybook(copybook)
            markMetaDirty(thumbnail: true)
        }
        .onChanged(of: rubber) { canvas.setRubber($0) }
        .onChanged(of: shown) { canvas.setDeskUp($0) }
        .onChanged(of: sealing) { on in
            if on { sealHand.takeUp() }
            canvas.setSeal(on ? sealHand : nil)
        }
        .onChanged(of: sealHand.seal) { _ in if sealing { canvas.setSeal(sealHand) } }
        .onChanged(of: snow) { canvas.setSnow($0, settled: artwork.snow?.fill ?? 0) }
        .onChanged(of: artwork.snow?.size) { _ in markMetaDirty(thumbnail: true) }
        // A panel hangs on a button of one layout: when the desk turns or folds into another, it
        // closes rather than open again later from somewhere else.
        .onChanged(of: tall) { _ in panel = nil }
        .onChanged(of: compact) { _ in panel = nil }
        .onChanged(of: ownBar) { _ in panel = nil }
        .onChanged(of: session.ink.drying) { _ in canvas.setEvaporation(session.ink.evaporation) }
        .onChange(of: scenePhase) { old, phase in
            // Save once while leaving `.active` (before `.background` revokes Metal command submission).
            if old == .active, phase != .active { save() }
            if phase == .active {
                if let pending = deferredSheetAction {
                    deferredSheetAction = nil
                    swap = nil
                    sheetHidden = false
                    pending()
                    canvas.resetZoom()
                    markInkDirty()
                    canvas.redraw()
                } else if sheetHidden, swap == nil {
                    sheetHidden = false
                    canvas.redraw()
                }
                if inkDirty || metaDirty { scheduleSave() }
            }
        }
        .sheet(isPresented: $makingSeal) {
            SealMakerView { sealHand.seal = $0 }
        }
        .fullScreenCover(isPresented: Binding(get: { replay != nil }, set: { if !$0 { replay = nil } })) {
            if let replay {
                PlaybackView(artwork: artwork, recording: replay) { self.replay = nil }
            }
        }
        .persistentSystemOverlays(.hidden)
        // Not before the work's own ink is on the sheet.
        .allowsHitTesting(laid)
    }

    // MARK: Pieces

    /// The canvas over the whole screen. At rest the sheet lies clear of the bar and the dock;
    /// zoomed, it runs on under both.
    private var deskLayout: some View {
        ZStack {
            sheet
            if let swap {
                PaperSwapOverlay(swap: swap).id(swap.id)
            }
        }
        // The desk runs on under the bar and over the home indicator, and under the column down
        // the side where there is one.
        .ignoresSafeArea(.container, edges: ownBar ? .all : [.top, .bottom])
        // A keyboard comes up only over a sheet (制印): the desk under it stays as it is.
        .ignoresSafeArea(.keyboard)
    }

    /// The dock, floating over the canvas and over the navigation bar too: where it runs up
    /// beside the title, the bar would otherwise take the touches meant for the inkstone.
    private var dockLayer: some View {
        GeometryReader { geo in
            let landscape = !compact && !tall && dockDownTheSide(in: geo.size)
            // With the column down the right, the dock down the side goes to the left instead.
            let onLeft = landscape && ownBar
            ZStack(alignment: landscape ? (onLeft ? .leading : .trailing) : .bottom) {
                Color.clear.allowsHitTesting(false)
                Group {
                    if tall {
                        tallDock(width: geo.size.width, height: folded ? geo.size.height / 2 - Self.creaseGap : nil)
                    } else if compact {
                        phoneDock(size: geo.size)
                    } else {
                        dock(landscape: landscape, onLeft: onLeft, size: CGSize(width: geo.size.width, height: geo.size.height - topClearance))
                            .padding(.top, landscape ? topClearance : 0)
                    }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { dockFrame = $0 }
            }
            .overlay(alignment: .top) {
                if ownBar {
                    // In the middle of what the dock leaves of the top.
                    topButtons
                        .frame(maxWidth: .infinity)
                        .padding(.leading, onLeft ? max(0, dockFrame.maxX - geo.frame(in: .global).minX) : 0)
                        // The layer runs under the column; the buttons keep to the left of it.
                        .padding(.trailing, bars.trailing)
                        .padding(.top, 10)
                }
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { deskSize = $0 }
        // Before iOS 18 a UIKit view in SwiftUI takes every touch within its frame, whatever its
        // own `isUserInteractionEnabled` says: these two cover the sheet, and would keep the
        // brush off it.
        .background { HingeReader(partlyOpen: $hingeBent).allowsHitTesting(false) }
        .background { ScreenCornerReader(corners: $screenCorners).ignoresSafeArea().allowsHitTesting(false) }
        .animation(.spring(duration: 0.45, bounce: 0.12), value: folded)
        // Beside the column down the right, the dock along the bottom runs on under it, to the
        // screen's edge.
        .ignoresSafeArea(.container, edges: ownBar ? .all : [.top, .bottom])
        // A keyboard comes up only over a sheet (制印): the desk under it stays as it is.
        .ignoresSafeArea(.keyboard)
    }

    /// The Duo's upright dock: the bar's buttons along its top, then the inkstone and the water
    /// bowl, large, side by side over the gauge and the paper, and the brushes down the right.
    /// `height`, when the hinge is bent: the whole of the half below the crease, the bowls and
    /// the brushes grown into it.
    private func tallDock(width: CGFloat, height: CGFloat? = nil) -> some View {
        let corner: CGFloat = 34
        let padding: CGFloat = 20
        let brushWidth: CGFloat = height == nil ? 230 : 200
        let left = width - 24 - 2 * padding - brushWidth - 16
        let bowl = min(height == nil ? 210 : 240, (left - 18) / 2)
        // The brushes stand about as tall as the bowls, the gauge and the paper beside them do,
        // or as the half below the crease leaves them: fewer of them rather than a taller dock.
        let paper = min(130, left * 0.36) / 2.0.squareRoot() + 20
        let beside = bowl + 16 + paper
        let room = max(beside * Self.brushOverhang, height.map { $0 - 12 - 2 * padding - 40 - 2 * 18 } ?? 0)
        let brushes = BrushDock.count(fitting: room, scale: dockScale)
        return VStack(spacing: 18) {
            tallButtons
            if height != nil { Spacer(minLength: 0) }
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 16) {
                    HStack(spacing: 18) {
                        inkstone(side: bowl, rim: 4)
                        waterBowl(side: bowl, rim: 4)
                    }
                    HStack(alignment: .center, spacing: 18) {
                        gauge()
                        paperCorner(landscape: true).frame(width: min(130, left * 0.36))
                    }
                }
                .frame(width: left)
                brushDock(count: brushes)
                    .frame(width: brushWidth, alignment: .leading)
                    .padding(.trailing, -padding)
                    .touchesInside()
            }
            if height != nil { Spacer(minLength: 0) }
        }
        .padding(padding)
        .frame(width: width - 24, height: height.map { $0 - 12 })
        .dockSurface(radii: dockRadii, fallback: corner, light: desk.isLight)
        // The seal lying on the rest is drawn over the dock, and is cut off where the dock ends.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { canvas.setSealDock($0) }
        .environment(\.colorScheme, desk.isLight ? .light : .dark)
        .padding([.horizontal, .bottom], 12)
    }

    /// The bar's buttons, on the Duo's upright dock: back, undo and redo to the left, the rest to
    /// the right, each opening its panel from where it stands.
    private var tallButtons: some View {
        HStack(spacing: 0) {
            backButtons(width: 46)
            Spacer(minLength: 8)
            otherButtons(width: 46)
        }
        .padding(.top, -4)
    }

    /// Back, undo and redo, in a glass capsule down the column on the right, where the system's
    /// own bar would have put them.
    private var columnButtons: some View {
        VStack(spacing: 2) {
            backButtons(width: 48)
        }
        .padding(.vertical, 6)
        .deskGlass(in: Capsule(), interactive: false)
        .environment(\.colorScheme, desk.isLight ? .light : .dark)
    }

    /// The other buttons, in a glass capsule along the top.
    private var topButtons: some View {
        HStack(spacing: 0) {
            otherButtons(width: compact ? 42 : 46)
        }
        .padding(.horizontal, 6)
        .deskGlass(in: Capsule(), interactive: false)
        // The capsule springs wider or narrower as the zoom reset comes and goes.
        .animation(.spring(duration: 0.45, bounce: 0.35), value: canvas.isZoomed)
        .environment(\.colorScheme, desk.isLight ? .light : .dark)
    }

    /// Back to the gallery, undo and redo.
    @ViewBuilder
    private func backButtons(width: CGFloat) -> some View {
        tallButton("返回作品集", "chevron.left", width: width) {
            save()
            onClose()
        }
        tallButton("撤销", "arrow.uturn.backward", enabled: canvas.canUndo, width: width) {
            canvas.undo()
            markInkDirty()
        }
        tallButton("重做", "arrow.uturn.forward", enabled: canvas.canRedo, width: width) {
            canvas.redo()
            markInkDirty()
        }
    }

    /// The rest of the bar's buttons, drawn by the desk itself (on the Duo's upright dock, or
    /// along the top beside the column): each opens its panel from where it stands. Only one
    /// layout shows them at a time.
    @ViewBuilder
    private func otherButtons(width: CGFloat) -> some View {
        if canvas.isZoomed {
            tallButton("还原缩放", "arrow.down.right.and.arrow.up.left", width: width) { canvas.resetZoom() }
                .transition(.scale(scale: 0.4).combined(with: .opacity))
        }
        tallButton("分享或保存图片", "square.and.arrow.up", width: width) { panel = .share }
            .background { ShareAnchor(anchor: shareAnchor) }
            .popover(isPresented: panelBinding(.share)) { sharePanel }
        tallButton("书写回放", "play.circle", enabled: canvas.canReplay, width: width) {
            save()
            replay = canvas.recording
        }
        tallButton("换一张新纸", "doc.badge.plus", width: width) { confirmingClear = true }
            .modifier(clearConfirmation)
        if store.isSample(artwork) {
            tallButton("恢复范例", "arrow.counterclockwise", width: width) { confirmingReset = true }
                .modifier(resetConfirmation)
        }
        tallButton("字帖：铺一张图片照着写", "photo", width: width) { panel = .copybook }
            .popover(isPresented: panelBinding(.copybook)) { copybookPanel }
        tallButton("特效", "sparkles", width: width) { panel = .effects }
            .popover(isPresented: panelBinding(.effects)) { EffectsPanel(session: session, snow: $artwork.snow, preview: { canvas.setSnow($0) }).panelBackground() }
        tallButton("书桌：桌面材质", "square.stack.3d.down.right", width: width) { panel = .desk }
            .popover(isPresented: panelBinding(.desk)) { DeskPanel().panelBackground() }
        tallButton("笔：压感灵敏度、防抖", "pencil.tip", width: width) { panel = .pen }
            .popover(isPresented: panelBinding(.pen)) { PenPanel(session: session).panelBackground() }
    }

    private func tallButton(_ label: LocalizedStringKey, _ symbol: String, enabled: Bool = true, width: CGFloat = 46, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(desk.textColor.opacity(enabled ? 0.9 : 0.28))
                .frame(width: width, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    /// Whether the dock goes down the right rather than along the bottom: whichever leaves the
    /// sheet, fitted as it is when not zoomed, the larger on screen.
    private func dockDownTheSide(in size: CGSize) -> Bool {
        let aspect = CGFloat(artwork.widthCM / max(artwork.heightCM, 0.01))
        // The desk's own buttons along the top float over the sheet: they take no room from it.
        let height = size.height - topClearance
        // How much each dock takes, as dock(landscape:size:) lays it out, margins included.
        let sideBowl = sideBowl(height: size.height - topClearance)
        // Too short a screen for the dock down the side: along the bottom it goes.
        guard sideBowl >= 64 else { return false }
        let side = sideBowl + 52 + 12
        let across = size.width - 24 - 28 - 250 - 24 - 6 * 12 - 10
        let bottomBowl = max(72, min(170, across / 2.7))
        let bottom = max(bottomBowl + 64, bottomBowl + 30 + 28, BrushDock.height(scale: dockScale, count: bottomBrushes(bowl: bottomBowl)) + 28) + 12
        /// The sheet's area fitted into a free space, 16 clear of its edges as the canvas does.
        func shown(_ w: CGFloat, _ h: CGFloat) -> CGFloat {
            let fw = max(0, min(w - 32, (h - 32) * aspect))
            return fw * fw / aspect
        }
        // The sheet at rest keeps clear of the column down the right, which the dock runs under.
        let width = size.width - (ownBar ? bars.trailing : 0)
        return shown(width - side, height) > shown(width, height - bottom)
    }

    /// The bowls' size down the side, in a space `height` tall: a sixth of it, or less where the
    /// two bowls, the gauge, the brushes, the paper (about 0.7 of a bowl, and its label) and the
    /// gaps, padding and margins would not fit otherwise.
    private func sideBowl(height: CGFloat) -> CGFloat {
        min(176, height * 0.165, sideBowl(height: height, brushes: sideBrushes(height: height)))
    }

    /// The bowls' size down the side with so many brushes on the rest, were the height all that
    /// held them back.
    private func sideBowl(height: CGFloat, brushes: Int) -> CGFloat {
        let fixed: CGFloat = 24 + 28 + 22 + 6 * 10 + 20
        return (height - fixed - BrushDock.height(scale: dockScale, count: brushes)) / 2.71
    }

    /// How many brushes lie on the rest down the side: as many as leave the bowls near enough
    /// the size they would have with the room to spare.
    private func sideBrushes(height: CGFloat) -> Int {
        let wanted = min(176, height * 0.165) * 0.85
        return (1...BrushKind.presets.count).last { sideBowl(height: height, brushes: $0) >= wanted } ?? 1
    }

    /// How many brushes lie on the rest along the bottom: as many as stand about as tall as
    /// the bowls make the dock, so that the sheet above keeps the room.
    private func bottomBrushes(bowl: CGFloat) -> Int {
        BrushDock.count(fitting: (bowl + 64 - 28) * Self.brushOverhang, scale: dockScale)
    }

    /// How much taller than what lies beside them the brushes may stand before one is put away.
    private static let brushOverhang: CGFloat = 1.08

    /// Bigger brushes where the screen has the room.
    private var dockScale: CGFloat {
        compact ? 0.8 : UIScreen.main.bounds.height > 950 || UIScreen.main.bounds.width > 1300 ? 1.3 : 1.1
    }

    /// What covers the canvas's edges, in screen terms (leading is the left edge): the bar
    /// where it takes the top, and the dock along the bottom or down one side.
    private var sheetInsets: EdgeInsets {
        // The canvas runs under the column down the right, but the sheet at rest keeps clear of
        // it: only zoomed does it reach in there.
        // A couplet's sheets also keep clear of the switcher between them, under the bar.
        let switching = artwork.couplet.map { !$0.spec.single } ?? false
        let top = switching ? (ownBar ? Self.topButtonsBottom : bars.top) + 50 : topClearance
        var insets = EdgeInsets(top: top, leading: 0, bottom: 0, trailing: ownBar ? bars.trailing : 0)
        let canvas = canvasFrame, dock = dockFrame
        guard canvas.width > 1, dock.width > 1 else { return insets }
        if dock.width < canvas.width * 0.6 {
            // Down one side.
            if dock.midX > canvas.midX { insets.trailing = canvas.maxX - dock.minX } else { insets.leading = dock.maxX - canvas.minX }
        } else {
            insets.bottom = canvas.maxY - dock.minY
        }
        // Bent at the hinge: the sheet stays above the crease, clear of it.
        if folded { insets.bottom = max(insets.bottom, canvas.maxY - (canvas.minY + deskSize.height / 2 - Self.creaseGap)) }
        return insets
    }

    /// Whether the narrow bar's extra buttons go under a menu of our own; from iOS 27 the
    /// system overflows the bar by itself.
    private var foldsIntoMenu: Bool {
        if #available(iOS 27, *) { return false }
        return compact
    }

    /// The narrow bar's extra buttons. Their panels, which come up from the bottom here, and the
    /// question before a new sheet are hung on the desk, as the buttons may sit in a menu.
    @ViewBuilder
    private var narrowButtons: some View {
        Button { confirmingClear = true } label: { Label("换一张新纸", systemImage: "doc.badge.plus") }
        if store.isSample(artwork) {
            Button { confirmingReset = true } label: { Label("恢复范例", systemImage: "arrow.counterclockwise") }
        }
        Button { panel = .copybook } label: { Label("字帖", systemImage: "photo") }
        Button { panel = .effects } label: { Label("特效", systemImage: "sparkles") }
        Button { panel = .desk } label: { Label("桌面", systemImage: "square.stack.3d.down.right") }
        Button { panel = .pen } label: { Label("笔：压感灵敏度、防抖", systemImage: "pencil.tip") }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        // On the Duo held upright the buttons are on the dock instead; only the title stays. Beside
        // the column down the right the desk draws them itself, and there is no bar.
        if !tall && !ownBar {
            barItems
        }
    }

    @ToolbarContentBuilder
    private var barItems: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarLeading) {
            Button {
                save()
                onClose()
            } label: {
                Label("返回作品集", systemImage: "chevron.left")
            }
            Button {
                canvas.undo()
                markInkDirty()
            } label: {
                Label("撤销", systemImage: "arrow.uturn.backward")
            }
            .disabled(!canvas.canUndo)
            Button {
                canvas.redo()
                markInkDirty()
            } label: {
                Label("重做", systemImage: "arrow.uturn.forward")
            }
            .disabled(!canvas.canRedo)
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if canvas.isZoomed {
                Button { canvas.resetZoom() } label: {
                    Label("还原缩放", systemImage: "arrow.down.right.and.arrow.up.left")
                }
            }
            Button { panel = .share } label: {
                Label("分享或保存图片", systemImage: "square.and.arrow.up")
            }
            .background { if !compact { ShareAnchor(anchor: shareAnchor) } }
            .popover(isPresented: panelBinding(.share, shown: !compact)) { sharePanel }
            Button {
                save()
                replay = canvas.recording
            } label: {
                Label("书写回放", systemImage: "play.circle")
            }
            .disabled(!canvas.canReplay)
            if foldsIntoMenu {
                // Before iOS 27 a narrow bar does not overflow by itself: the rest go under one button.
                Menu {
                    narrowButtons
                } label: {
                    Label("更多", systemImage: "ellipsis")
                }
            } else if compact {
                // The system moves what does not fit into its own overflow menu, all in one list.
                narrowButtons
            } else {
                Button { confirmingClear = true } label: { Label("换一张新纸", systemImage: "doc.badge.plus") }
                    .modifier(clearConfirmation)
                if store.isSample(artwork) {
                    Button { confirmingReset = true } label: { Label("恢复范例", systemImage: "arrow.counterclockwise") }
                        .modifier(resetConfirmation)
                }
                Button { panel = .copybook } label: { Label("字帖：铺一张图片照着写", systemImage: "photo") }
                    .popover(isPresented: panelBinding(.copybook)) { copybookPanel }
                Button { panel = .effects } label: { Label("特效", systemImage: "sparkles") }
                    .popover(isPresented: panelBinding(.effects)) { EffectsPanel(session: session, snow: $artwork.snow, preview: { canvas.setSnow($0) }).panelBackground() }
                Button { panel = .desk } label: { Label("书桌：桌面材质", systemImage: "square.stack.3d.down.right") }
                    .popover(isPresented: panelBinding(.desk)) { DeskPanel().panelBackground() }
                Button { panel = .pen } label: { Label("笔：压感灵敏度、防抖", systemImage: "pencil.tip") }
                    .popover(isPresented: panelBinding(.pen)) { PenPanel(session: session).panelBackground() }
            }
        }
    }

    @ViewBuilder
    private var sharePanel: some View {
        if let part = artwork.couplet, !part.spec.single {
            CoupletSharePanel(canvas: canvas, current: artwork) { urls in
                panel = nil
                shareAnchor.present(urls)
            }
            .panelBackground()
        } else {
            singleSharePanel
        }
    }

    private var singleSharePanel: some View {
        SharePanel(canvas: canvas, title: artwork.title, hasGuides: artwork.guide.style != .none,
                   hasCopybook: artwork.copybook?.isHidden == false && canvas.hasCopybookImage,
                   hasEffects: artwork.snow != nil) { url in
            panel = nil
            shareAnchor.present(url)
        }
        .panelBackground()
    }

    private var copybookPanel: some View {
        CopybookPanel(copybook: $artwork.copybook,
                      fittingWidth: { Copybook.fittingWidth(aspect: $0.aspect, sheetWidthCM: artwork.widthCM, sheetHeightCM: artwork.heightCM) },
                      onPick: takeCopybook,
                      onPlace: {
                          artwork.copybook?.hidden = nil
                          canvas.setCopybook(artwork.copybook)
                          panel = nil
                          canvas.setPlacingCopybook(true)
                      },
                      onRemove: {
                          canvas.setPlacingCopybook(false)
                          canvas.setCopybookImage(nil)
                          store.saveCopybook(nil, for: artwork)
                          artwork.copybook = nil
                      })
        .panelBackground()
    }

    /// Asks before the sheet is thrown away for a fresh one.
    private var clearConfirmation: some ViewModifier { ClearConfirmation(shown: $confirmingClear) { changeSheet { canvas.clear() } } }

    /// Asks before a sample goes back to how it came. Like the one above it hangs on the button
    /// that asks, or on the desk where that button sits in a menu: on an iPad the question comes
    /// up as a popover, and one hung on the whole desk has nowhere to show.
    private var resetConfirmation: some ViewModifier { ResetConfirmation(shown: $confirmingReset, reset: resetSample) }

    private var sheet: some View {
        let insets = sheetInsets
        return PaperCanvas(controller: canvas, brush: session.brushState, insets: insets)
            .opacity(sheetHidden ? 0 : 1)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                canvasFrame = $0
                onCanvasFrame(restFrame, sheetAspect)
            }
            .onChanged(of: restFrame) { onCanvasFrame($0, sheetAspect) }
            .overlay(alignment: .bottom) { if canvas.placingCopybook { placingBar.padding(.bottom, insets.bottom) } }
            .overlay(alignment: .bottom) {
                if sealing, !canvas.placingCopybook {
                    SealTipView(hand: sealHand)
                        .environment(\.colorScheme, desk.isLight ? .light : .dark)
                        .padding(.bottom, insets.bottom + 14)
                        .padding(.leading, insets.leading)
                        .padding(.trailing, insets.trailing)
                        .transition(.opacity)
                }
            }
            .animation(.spring(duration: 0.3), value: sealing)
            .overlay(alignment: .top) {
                if dryShown || store.lastSaveError != nil {
                    notice(dryShown ? "笔上已经没有墨了，先去蘸墨吧" : "没能保存，请检查设备的存储空间")
                        // Below the desk's own buttons along the top, which float over the sheet.
                        .padding(.top, insets.top + (ownBar ? Self.topButtonsBottom + 10 : 16))
                        .padding(.leading, insets.leading)
                        .padding(.trailing, insets.trailing)
                        .transition(.opacity.combined(with: .offset(y: -10)))
                }
            }
            .animation(.spring(duration: 0.3), value: dryShown)
            .animation(.spring(duration: 0.3), value: store.lastSaveError != nil)
    }

    /// Tells the writer the brush has no ink left on it, or that the work could not be saved. It
    /// takes no touches, so the pen can go on over it.
    private func notice(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.system(size: 15, weight: .semibold, design: .serif))
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .frame(minHeight: 40)
            .background(.regularMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.2), radius: 10, y: 3)
            .environment(\.colorScheme, desk.isLight ? .light : .dark)
            .padding(.horizontal, 12)
            .allowsHitTesting(false)
            .accessibilityAddTraits(.isStaticText)
    }

    private func showDry() {
        dryShown = true
        dryTask?.cancel()
        dryTask = Task {
            try? await Task.sleep(for: .seconds(2.4))
            if !Task.isCancelled { dryShown = false }
        }
    }

    /// While the copybook is being placed: what the hand can do, and the way out.
    private var placingBar: some View {
        HStack(spacing: 12) {
            ViewThatFits(in: .horizontal) {
                Text("拖动移动 · 拖四角缩放 · 拖上方圆点旋转 · 双指缩放旋转")
                Text("拖动移动 · 四角缩放 · 圆点旋转")
                EmptyView()
            }
            .font(.system(size: 13))
            .lineLimit(1)
            Button {
                canvas.setPlacingCopybook(false)
            } label: {
                Text("完成")
                    .font(.system(size: 15, weight: .semibold))
                    .padding(.horizontal, 18)
                    .frame(height: 40)
                    .background(Capsule().fill(Color.primary.opacity(0.88)))
                    .foregroundStyle(Color(.systemBackground))
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .frame(height: 52)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.2), radius: 10, y: 3)
        .environment(\.colorScheme, desk.isLight ? .light : .dark)
        .padding(.horizontal, 12)
        .padding(.bottom, 18)
    }

    /// Takes a picked picture as the work's copybook: upright, no larger than it need be, laid
    /// whole on the sheet and ready to be placed by hand.
    private func takeCopybook(_ image: UIImage) {
        let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let k = min(1, 2400 / max(pixels.width, pixels.height, 1))
        let size = CGSize(width: max(1, (pixels.width * k).rounded()), height: max(1, (pixels.height * k).rounded()))
        let opaque = image.cgImage.map { [.none, .noneSkipFirst, .noneSkipLast].contains($0.alphaInfo) } ?? true
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = opaque
        format.preferredRange = .standard
        let upright = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        // A photograph stays a JPEG; anything else may be see-through.
        guard let data = opaque ? upright.jpegData(compressionQuality: 0.9) : upright.pngData() else { return }
        store.saveCopybook(data, for: artwork)
        canvas.setCopybookImage(upright)
        let copybook = Copybook.fit(pixelWidth: Int(size.width), pixelHeight: Int(size.height),
                                    sheetWidthCM: artwork.widthCM, sheetHeightCM: artwork.heightCM)
        artwork.copybook = copybook
        canvas.setCopybook(copybook)
        panel = nil
        canvas.setPlacingCopybook(true)
    }

    /// A small glass button sitting on the rim of a bowl.
    private func rimButton(_ symbol: String, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary.opacity(0.9))
                .frame(width: 36, height: 36)
                .contentShape(Circle())
                .deskGlass(in: Circle())
        }
        .buttonStyle(.plain)
        .environment(\.colorScheme, desk.isLight ? .light : .dark)
        .accessibilityLabel(label)
    }

    /// 砚台，右下角换墨色。
    /// With a seal in the hand the paste box stands in its place.
    @ViewBuilder
    private func inkstone(side: CGFloat, rim: CGFloat) -> some View {
        if sealing {
            SealDish(hand: sealHand).frame(width: side, height: side)
        } else {
            InkstoneCanvas(brush: session.brushState, ink: session.ink, brushKind: session.brush)
                .frame(width: side, height: side)
                .overlay(alignment: .bottomTrailing) {
                    rimButton("paintpalette", label: "墨：颜色、浓淡、风干速度") { panel = .ink }
                        .popover(isPresented: panelBinding(.ink)) { InkPanel(session: session).panelBackground() }
                        .offset(x: rim, y: 4)
                }
        }
    }

    /// 含墨, or with a seal in the hand how large it prints.
    @ViewBuilder
    private func gauge(vertical: Bool = false) -> some View {
        if sealing {
            SealSizeGauge(hand: sealHand, vertical: vertical) { canvas.previewSeal($0) }
        } else {
            LiveLoadGauge(meter: session.meter, color: inkColor, vertical: vertical)
        }
    }

    /// 清水盂：把笔伸进去涮动洗笔，水浑了点右下角换水。
    /// With a seal in the hand its face lies in the bowl's place.
    @ViewBuilder
    private func waterBowl(side: CGFloat, rim: CGFloat) -> some View {
        if sealing {
            SealFaceView(hand: sealHand).frame(width: side, height: side)
        } else {
            InkstoneCanvas(brush: session.brushState, ink: session.ink, brushKind: session.brush, water: true, epoch: session.waterEpoch)
                .frame(width: side, height: side)
                .overlay(alignment: .bottomTrailing) {
                    rimButton("arrow.triangle.2.circlepath", label: "换一盂清水") { session.changeWater() }
                        .offset(x: rim, y: 4)
                }
        }
    }

    /// The tools, on a floating glass dock: down the right in landscape (the left, `onLeft`,
    /// where the system's column takes the right), along the bottom in portrait. Inkstone and
    /// water bowl are the same size; the paper settings come last.
    private func dock(landscape: Bool, onLeft: Bool = false, size: CGSize) -> some View {
        let corner: CGFloat = 30
        let spacing: CGFloat = landscape ? 10 : 12
        let stack = landscape ? AnyLayout(VStackLayout(spacing: spacing)) : AnyLayout(HStackLayout(spacing: spacing))
        // Along the bottom everything has to fit across the screen, so the bowls take what the
        // gauge, the brushes and the paper leave: two bowls, the paper at about 0.7 of a bowl,
        // the gauge, the brush heads, the six gaps and the dock's padding and margins.
        let brushWidth: CGFloat = 250
        let gaugeWidth: CGFloat = 24
        let across = size.width - 24 - 28 - brushWidth - gaugeWidth - 6 * spacing - 10
        let bowl: CGFloat = landscape ? sideBowl(height: size.height) : max(72, min(170, across / 2.7))
        return stack {
            // In landscape the dock is wider than a bowl by 12 a side, and the gauge below fills
            // it: the rim buttons reach out to the gauge's right end.
            inkstone(side: bowl, rim: landscape ? 12 : 4)
            waterBowl(side: bowl, rim: landscape ? 12 : 4)
            gauge(vertical: !landscape)
                .frame(width: landscape ? nil : gaugeWidth, height: landscape ? nil : bowl)
                .padding(.top, landscape ? 6 : 0)
            Spacer(minLength: 0)
            if landscape {
                brushDock(count: sideBrushes(height: size.height), margin: onLeft ? 12 : 0)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, -14)
                    .touchesInside()
                Spacer(minLength: 0)
                paperCorner(landscape: true).frame(width: bowl)
            } else {
                // The paper before the brushes, which lie against the right end as they do in
                // landscape: only the heads, the handles running off the dock's edge.
                paperCorner(landscape: false).frame(height: bowl + 30)
                Spacer(minLength: 0)
                brushDock(count: bottomBrushes(bowl: bowl))
                    .frame(width: brushWidth, alignment: .leading)
                    .padding(.trailing, -14)
                    .touchesInside()
            }
        }
        .padding(14)
        // Along the bottom the dock is as tall as its tallest piece (the brushes can stand taller
        // than a small bowl), and no wider than the screen.
        .frame(width: landscape ? bowl + 52 : nil)
        .frame(minHeight: landscape ? nil : bowl + 64)
        .fixedSize(horizontal: false, vertical: !landscape)
        .frame(maxWidth: landscape ? nil : size.width - 24)
        .dockSurface(radii: dockRadii, fallback: corner, light: desk.isLight)
        // The seal lying on the rest is drawn over the dock, and is cut off where the dock ends.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { canvas.setSealDock($0) }
        .environment(\.colorScheme, desk.isLight ? .light : .dark)
        .padding(landscape ? EdgeInsets(top: 12, leading: onLeft ? 12 : 0, bottom: 12, trailing: onLeft ? 0 : 12)
                           : EdgeInsets(top: 0, leading: 12, bottom: 12, trailing: 12))
    }

    /// The iPhone's dock, along the bottom: the two bowls side by side, the gauge and the paper
    /// under them, and the brushes down the right.
    private func phoneDock(size: CGSize) -> some View {
        let corner: CGFloat = 28
        let brushWidth: CGFloat = 178
        let left = max(120, size.width - 24 - 24 - brushWidth - 10)
        let bowl = (left - 10) / 2
        // The brushes stand about as tall as the bowls, the gauge and the paper beside them:
        // fewer of them on a narrow screen, rather than a dock taller than the rest needs.
        let beside = bowl + 10 + 14 + 10 + left * 0.66 / 2.0.squareRoot() + 20
        let brushes = BrushDock.count(fitting: beside * Self.brushOverhang, scale: dockScale)
        return HStack(alignment: .center, spacing: 10) {
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    inkstone(side: bowl, rim: 2)
                    waterBowl(side: bowl, rim: 2)
                }
                gauge()
                paperCorner(landscape: true).frame(width: left * 0.66)
            }
            .frame(width: left)
            brushDock(count: brushes)
                .frame(width: brushWidth, alignment: .leading)
                .padding(.trailing, -12)
                .touchesInside()
        }
        .padding(12)
        .frame(width: size.width - 24)
        .dockSurface(radii: dockRadii, fallback: corner, light: desk.isLight)
        // The seal lying on the rest is drawn over the dock, and is cut off where the dock ends.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { canvas.setSealDock($0) }
        .environment(\.colorScheme, desk.isLight ? .light : .dark)
        .padding([.horizontal, .bottom], 12)
    }

    /// `margin`: how far in from the layer's left edge the dock itself starts.
    private func brushDock(count: Int, margin: CGFloat = 12) -> some View {
        var dock = BrushDock(session: session, meter: session.meter, scale: dockScale, count: count, sealing: sealing) { kind in
            if sealing {
                // Taking a brush puts the seal down.
                sealing = false
                session.erasing = false
                session.brush = kind
            } else if session.erasing {
                session.erasing = false
                session.brush = kind
            } else if session.brush.id == kind.id {
                panel = .brush
            } else {
                session.brush = kind
            }
        } onRubber: {
            // The first touch picks the rubber up; a touch while it is in the hand opens its
            // settings. Taking a brush from the rest puts it down.
            if sealing {
                sealing = false
                session.erasing = true
            } else if session.erasing { panel = .eraser } else { session.erasing = true }
        } onSeal: {
            // The seal is a tool like the rest: taking it up puts the brush or the rubber down,
            // and taking one of them puts it down. A touch while it is in the hand brings up the
            // seals to choose from.
            if sealing {
                panel = .seal
            } else {
                canvas.setPlacingCopybook(false)
                sealing = true
            }
        }
        dock.sealPanel = panelBinding(.seal)
        dock.leading = dockFrame.width > 1 ? dockFrame.minX + margin : nil
        dock.onSealFrame = { canvas.setSealRest($0) }
        dock.sealSolid = SealArt.solid
        dock.sealChoices = AnyView(SealPanel(hand: sealHand, onPick: { panel = nil }, onMake: {
            wantsSealMaker = true
            panel = nil
        }).panelBackground().onDisappear {
            // Only once the panel has gone: a sheet does not come up over one that is leaving.
            guard wantsSealMaker else { return }
            wantsSealMaker = false
            makingSeal = true
        })
        return dock
        .popover(isPresented: panelBinding(.brush), arrowEdge: .trailing) { BrushPanel(session: session).panelBackground() }
        // On a view of its own: two popovers on one view do not both present.
        .background {
            Color.clear.popover(isPresented: panelBinding(.eraser), arrowEdge: .trailing) {
                EraserPanel(session: session, hasGuides: artwork.guide.style != .none).panelBackground()
            }
        }

    }

    private func paperCorner(landscape: Bool) -> some View {
        Button {
            panel = .paper
        } label: {
            VStack(spacing: 4) {
                // A sheet in the proportions of writing paper: lying across the upright dock,
                // standing in the one along the bottom.
                PaperStack(paper: artwork.paper)
                    .aspectRatio(landscape ? 2.0.squareRoot() : 1 / 2.0.squareRoot(), contentMode: .fit)
                DeskLabel(text: "\(Int(artwork.widthCM))×\(Int(artwork.heightCM))")
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("纸：纸质、尺寸、辅助线")
        .sheet(isPresented: panelBinding(.paper)) {
            if let part = artwork.couplet {
                ChangeCoupletView(current: part.spec) { spec in
                    panel = nil
                    changeCouplet(spec)
                }
                .sheetEditorSizing()
            } else {
            ChangeSheetView(current: SheetSpec(artwork)) { spec, resized in
                panel = nil
                let nextDecor = spec.decor?.isEmpty == true ? nil : spec.decor
                guard resized else {
                    artwork.paperID = spec.paperID
                    artwork.guide = spec.guide
                    artwork.decor = nextDecor
                    return
                }
                // Snapshot the old sheet before applying the new spec so the crumple animation shows the old paper.
                changeSheet {
                    artwork.paperID = spec.paperID
                    artwork.guide = spec.guide
                    artwork.decor = nextDecor
                    artwork.widthCM = spec.widthCM
                    artwork.heightCM = spec.heightCM
                    canvas.setPaper(artwork.paper)
                    canvas.setGuide(artwork.guide)
                    canvas.layOut(widthCM: spec.widthCM, heightCM: spec.heightCM, ink: nil)
                    setDecor()
                }
            }
            .sheetEditorSizing()
            }
        }
    }

    // MARK: 恢复范例

    /// A sample work back as it came with the app, on the desk as it is: its ink is written again
    /// from the recording first, which takes a moment.
    private func resetSample() {
        guard !resetting else { return }
        resetting = true
        panel = nil
        saveTask?.cancel()
        inkDirty = false
        metaDirty = false
        thumbDirty = false
        canvas.setPlacingCopybook(false)
        Task {
            if let fresh = await store.resetSample(artwork) {
                artwork = fresh
                if canUseGPU {
                    open()
                    canvas.resetZoom()
                } else {
                    deferredSheetAction = { open() }
                }
            }
            // The changes to the work above are not edits to be saved: let them pass first.
            try? await Task.sleep(for: .milliseconds(300))
            inkDirty = false
            metaDirty = false
            thumbDirty = false
            saveTask?.cancel()
            resetting = false
        }
    }

    private var resetCover: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView(value: store.preparing[artwork.id] ?? 0)
                    .frame(width: 180)
                Text("正在恢复范例…")
                    .font(.system(size: 14, weight: .medium))
            }
            .padding(22)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        }
        .environment(\.colorScheme, .dark)
    }

    /// The decoration printed under the ink, drawn for the sheet as it is now laid.
    private func setDecor() {
        canvas.setDecor(artwork.printedDecor, widthCM: artwork.widthCM, heightCM: artwork.heightCM,
                        diamond: artwork.couplet?.spec.single == true)
    }

    /// New paper or guides for every sheet of the couplet; their sizes stay.
    private func changeCouplet(_ spec: CoupletSpec) {
        var others: [Artwork] = []
        for var sheet in store.members(of: artwork) where sheet.id != artwork.id {
            sheet.paperID = spec.paperID
            sheet.guide.style = spec.style
            sheet.couplet?.spec = spec
            store.update(sheet)
            others.append(sheet)
        }
        // The other two sheets' pictures in the gallery, drawn again from their ink.
        Task {
            for sheet in others {
                try? await Task.sleep(for: .milliseconds(50))
                guard canUseGPU else { break }
                if let image = CoupletPictures.picture(sheet, store: store, guides: true, paper: true, maxSide: 900) {
                    store.saveThumbnail(image, for: sheet)
                }
            }
        }
        artwork.couplet?.spec = spec
        artwork.paperID = spec.paperID
        artwork.guide.style = spec.style
    }

    /// The couplet's other sheets: the one on the desk is put away and `role` laid in its place.
    private func switchSheet(to role: CoupletRole) {
        guard artwork.couplet?.role != role, swap == nil,
              let next = store.members(of: artwork).first(where: { $0.couplet?.role == role }) else { return }
        save()
        panel = nil
        canvas.setPlacingCopybook(false)
        artwork = next
        store.editing = next.id
        open()
        canvas.resetZoom()
        inkDirty = false
        metaDirty = false
        thumbDirty = false
        saveTask?.cancel()
    }

    /// 上联, 下联, 横批: which of the couplet's sheets is on the desk.
    @ViewBuilder
    private var coupletSwitcher: some View {
        if let part = artwork.couplet, !part.spec.single {
            HStack(spacing: 2) {
                ForEach([CoupletRole.banner, .upper, .lower], id: \.self) { role in
                    let on = part.role == role
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { switchSheet(to: role) }
                    } label: {
                        Text(role.localizedName)
                            .font(.system(size: 14, weight: on ? .semibold : .regular))
                            .padding(.horizontal, 14)
                            .frame(height: 34)
                            .background { if on { Capsule().fill(.white.opacity(desk.isLight ? 0.9 : 0.18)) } }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(3)
            .deskGlass(in: Capsule(), interactive: false)
            .foregroundStyle(desk.textColor)
            .environment(\.colorScheme, desk.isLight ? .light : .dark)
        }
    }

    /// Lays a new sheet with `lay`, crumpling the old one into the waste-paper basket on the way.
    /// A zoomed sheet first eases back to rest, so it is the whole sheet that is thrown away.
    private func changeSheet(_ lay: @escaping () -> Void) {
        guard canUseGPU else {
            deferredSheetAction = lay
            return
        }
        guard canvas.isZoomed, !reduceMotion, swap == nil else { throwAwaySheet(lay); return }
        Task {
            await canvas.unzoom()
            guard canUseGPU else {
                deferredSheetAction = lay
                return
            }
            throwAwaySheet(lay)
        }
    }

    private func throwAwaySheet(_ lay: @escaping () -> Void) {
        guard canUseGPU else {
            deferredSheetAction = lay
            return
        }
        let scale = UIScreen.main.scale
        let side = { (r: CGRect) in Int(max(r.width, r.height) * scale) }
        guard !reduceMotion, swap == nil,
              let from = canvas.sheetFrame,
              let old = canvas.picture(guides: true, effects: true, maxSide: side(from)) else {
            guard canUseGPU else {
                deferredSheetAction = lay
                return
            }
            lay()
            canvas.resetZoom()
            markInkDirty()
            return
        }
        // Along the bottom in portrait, the dock: the basket stands on it. Down the left side
        // (the Duo held sideways), the basket rises beside it rather than behind it.
        let portrait = dockFrame.width > dockFrame.height
        let onLeft = !portrait && dockFrame.minX < (canvas.sheetFrame?.minX ?? 0)
        let next = PaperSwap(old: old, fresh: nil, from: from, to: from,
                             floor: portrait ? dockFrame.minY : nil, wall: onLeft ? dockFrame.maxX : nil)
        swap = next
        sheetHidden = true
        Task {
            // The old sheet's picture is up first, then the sheet under it is changed: the
            // emptied sheet is never seen flat.
            try? await Task.sleep(for: .seconds(0.05))
            guard canUseGPU else {
                if swap?.id == next.id { swap = nil }
                sheetHidden = false
                deferredSheetAction = lay
                return
            }
            lay()
            canvas.resetZoom()
            markInkDirty()
            if canUseGPU, let to = canvas.sheetFrame {
                swap?.to = to
                swap?.fresh = canvas.picture(guides: true, maxSide: side(to))
            }
            // Shown a little before the picture over it starts to fade, so it has drawn by then.
            try? await Task.sleep(for: .seconds(SwapTiming.reveal - 0.25))
            sheetHidden = false
            if canUseGPU { canvas.redraw() }
            try? await Task.sleep(for: .seconds(SwapTiming.total - SwapTiming.reveal + 0.2))
            if swap?.id == next.id { swap = nil }
        }
    }

    /// Whether `which` is open, for the popover hung on one view; `shown` false leaves it to another.
    private func panelBinding(_ which: Panel, shown: Bool = true) -> Binding<Bool> {
        Binding(get: { shown && panel == which }, set: { if !$0, panel == which { panel = nil } })
    }

    // MARK: Loading & saving

    /// The work the desk opens with. Its ink is read off the main thread, so the sheet flying in
    /// from the gallery is not held up; until it is down, nothing on the desk is touched or saved.
    private func lay() async {
        let active = NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification)
        let sheet = await store.loadSheet(for: artwork)
        // Left for the background meanwhile: the system turns away what is sent to the GPU from
        // there, and the sheet would be called laid with its paper or its ink missing. What was
        // read is kept, and goes on the sheet when the app is back.
        if UIApplication.shared.applicationState == .background {
            for await _ in active { break }
        }
        guard !Task.isCancelled else { return }
        open(sheet)
        laid = true
        onLaid()
    }

    /// Puts `artwork` on the desk, with its ink as given or else read here and now.
    private func open(_ sheet: (ink: Data?, fine: Data?, recording: InkRecording?)? = nil) {
        let sheet = sheet ?? (store.loadInk(for: artwork), store.loadFine(for: artwork), store.loadRecording(for: artwork))
        store.editing = artwork.id
        canvas.setPaper(artwork.paper)
        canvas.setGuide(artwork.guide)
        canvas.setEvaporation(session.ink.evaporation)
        canvas.layOut(widthCM: artwork.widthCM, heightCM: artwork.heightCM, ink: sheet.ink,
                      fine: sheet.fine, recording: sheet.recording)
        setDecor()
        // The snow lies again as deep as it had grown when the work was put away.
        canvas.setSnow(snow, settled: artwork.snow?.fill ?? 0)
        canvas.setCopybook(artwork.copybook)
        canvas.setCopybookImage(store.loadCopybook(for: artwork))
        canvas.onCopybook = { artwork.copybook = $0 }
        canvas.onStrokeEnd = { markInkDirty() }
        canvas.onDry = { showDry() }
        if ProcessInfo.processInfo.arguments.contains("-demo") { canvas.view?.runDemo() }
        #if DEBUG
        showForScreenshot()
        #endif
    }

    #if DEBUG
    /// Store screenshots (marketing/appstore): `-shotPanel <name>` opens a panel and
    /// `-shotReplay YES` starts the replay, once the desk has settled.
    private func showForScreenshot() {
        let defaults = UserDefaults.standard
        let wanted: Panel? = switch defaults.string(forKey: "shotPanel") {
        case "brush": .brush
        case "ink": .ink
        case "paper": .paper
        case "desk": .desk
        case "pen": .pen
        case "share": .share
        case "copybook": .copybook
        case "effects": .effects
        default: nil
        }
        let replaying = defaults.bool(forKey: "shotReplay")
        guard wanted != nil || replaying else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if let wanted { panel = wanted }
            if replaying { replay = canvas.recording }
        }
    }
    #endif

    private func markInkDirty() {
        if ProcessInfo.processInfo.arguments.contains("-demo") || resetting { return }
        inkDirty = true
        metaDirty = true
        scheduleSave()
    }

    private func markMetaDirty(thumbnail: Bool = false) {
        if ProcessInfo.processInfo.arguments.contains("-demo") || resetting { return }
        metaDirty = true
        if thumbnail { thumbDirty = true }
        scheduleSave()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(10))
            while !Task.isCancelled && canvas.hasDrawingTouch {
                try? await Task.sleep(for: .milliseconds(250))
            }
            if !Task.isCancelled { save() }
        }
    }

    private func save() {
        saveTask?.cancel()
        // Whatever is on the desk while a sample is put back is not to be kept.
        if resetting { return }
        // Nor a sheet still bare, its ink not yet read: that would be saved over the ink.
        guard laid else { return }
        let allowGPU = canUseGPU
        // How deep the snow lies now goes with the work, and into its thumbnail.
        let fill = artwork.snow != nil ? canvas.snowFill : nil
        let settled = fill != nil && abs((fill ?? 0) - (artwork.snow?.fill ?? 0)) > 0.02
        if let fill { artwork.snow?.fill = fill }
        guard inkDirty else {
            if metaDirty || settled {
                if allowGPU, thumbDirty || settled, let thumbnail = canvas.thumbnail() {
                    store.saveThumbnail(thumbnail, for: artwork)
                }
                thumbDirty = false
                metaDirty = false
                store.update(artwork)
            }
            return
        }
        guard allowGPU, let export = canvas.export() else {
            if metaDirty {
                metaDirty = false
                store.update(artwork)
            }
            return
        }
        inkDirty = false
        metaDirty = false
        thumbDirty = false
        artwork.inkWidth = export.width
        artwork.inkHeight = export.height
        store.saveInk(export.ink, fine: export.fine, recording: export.recording, thumbnail: export.thumbnail, for: artwork)
        artwork.replayable = export.recording?.isReplayable ?? false
    }
}

private extension View {
    /// Takes touches only inside its own frame. The brushes run on past the dock's edge, cut off
    /// there, but where they are cut off is not where they stop taking touches: on the opened-out
    /// Duo held sideways the bar's buttons stand in a column just past the dock, and a finger
    /// meant for them would pick up a brush instead.
    func touchesInside() -> some View { contentShape(Rectangle()) }
}

/// "Put the sample back as it was?"
private struct ResetConfirmation: ViewModifier {
    @Binding var shown: Bool
    let reset: () -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog("恢复成范例原样？", isPresented: $shown, titleVisibility: .visible) {
            Button("恢复范例", role: .destructive, action: reset)
            Button("取消", role: .cancel) {}
        } message: {
            Text("纸张、尺寸、格子、装饰和字迹都回到范例原来的样子，之后写的和改的都会丢掉。")
        }
    }
}

/// "Lay a new sheet? The writing will be lost."
private struct ClearConfirmation: ViewModifier {
    @Binding var shown: Bool
    let clear: () -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog("换一张新纸？当前字迹会被清空", isPresented: $shown, titleVisibility: .visible) {
            Button("换新纸", role: .destructive, action: clear)
            Button("取消", role: .cancel) {}
        }
    }
}
