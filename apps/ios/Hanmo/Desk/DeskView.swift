import SwiftUI

/// The writing desk seen from above: felt and paper on the left, the four treasures on the right.
struct DeskView: View {
    @EnvironmentObject private var store: ArtworkStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State var artwork: Artwork
    /// Where the canvas sits on screen, for the zoom out of and back into the gallery.
    var onCanvasFrame: (CGRect) -> Void = { _ in }
    let onClose: () -> Void

    @StateObject private var session = DeskSession()
    @CurrentDesk private var desk
    @Environment(\.horizontalSizeClass) private var sizeClass
    @StateObject private var canvas = CanvasController()

    private enum Panel: Identifiable {
        case brush, ink, paper, desk, pen, share, eraser, copybook
        var id: Self { self }
    }
    @State private var panel: Panel?
    @State private var shareAnchor = ShareAnchor.Box()
    @State private var dirty = false
    @State private var saveTask: Task<Void, Never>?
    @State private var confirmingClear = false
    /// The writing being played back over the desk.
    @State private var replay: InkRecording?
    /// The old sheet being thrown away and the new one unrolled; the live sheet hides meanwhile.
    @State private var swap: PaperSwap?
    @State private var sheetHidden = false
    /// The "dip the brush" notice, shown for a while after the pen writes with a dry brush.
    @State private var dryShown = false
    @State private var dryTask: Task<Void, Never>?
    /// Where the dock lies on screen, for the basket to stand on in portrait.
    @State private var dockFrame: CGRect = .zero
    /// The radius of the screen's (or the window's) corners, once read: the dock's corners run
    /// concentric with them, its margin in.
    @State private var screenCorner: CGFloat?
    @State private var canvasFrame: CGRect = .zero
    /// How tall the brushes stand, which can set the height of the dock along the bottom.
    @State private var brushHeight: CGFloat = 0
    /// Where the sheet lies at rest, on screen: the canvas less what covers it.
    private var restFrame: CGRect {
        let i = sheetInsets
        return CGRect(x: canvasFrame.minX + i.leading, y: canvasFrame.minY + i.top,
                      width: max(1, canvasFrame.width - i.leading - i.trailing),
                      height: max(1, canvasFrame.height - i.top - i.bottom))
    }
    /// What the bars cover of the desk: the top bar, and on an iPhone Duo the column down the
    /// right that holds the status bar and the buttons.
    @State private var bars = EdgeInsets()
    /// How much of the top the sheet and the dock keep clear of at rest: all the bar where it has
    /// buttons, none where they stand in a column of their own down the side and only the title
    /// is left up there. The dock is laid over the bar, so the bar does not take its touches.
    private var topClearance: CGFloat { bars.trailing > 0 ? 0 : bars.top }
    /// The opened-out Duo held sideways: the bar's buttons stand in the system's column down the
    /// right. A panel cannot hang on them there: they have no size, and a popover pointing at one
    /// has nothing to point at (UIKit throws). The panels hang on a spot of the desk beside the
    /// column instead.
    private var barInColumn: Bool { !compact && !tall && bars.trailing > 0 }

    private var inkColor: Color { session.ink.color.rgb.color }

    /// What the canvas rubs out with, nil while writing. Whole cells need guides on the sheet.
    private var rubber: Rubber? {
        guard session.erasing else { return nil }
        return session.eraserMode == .cell && artwork.guide.style != .none ? .cell : .free(diameterCM: session.eraserSize)
    }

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
                    if compact {
                        // The share sheet needs a view on screen to come from; the button may be
                        // in the overflow menu.
                        ShareAnchor(anchor: shareAnchor)
                            .popover(isPresented: panelBinding(.share)) { sharePanel }
                        Color.clear.popover(isPresented: panelBinding(.copybook)) { copybookPanel }
                        Color.clear.popover(isPresented: panelBinding(.desk)) { DeskPanel().panelBackground() }
                        Color.clear.popover(isPresented: panelBinding(.pen)) { PenPanel(session: session).panelBackground() }
                        Color.clear.modifier(clearConfirmation)
                    }
                }
                .overlay(alignment: .trailing) {
                    if barInColumn { columnAnchors }
                }
                // The desk runs on under the bar.
                .toolbarBackground(.hidden, for: .navigationBar)
                .navigationTitle($artwork.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbarRole(.editor)
                .toolbar { toolbar }
                .tint(desk.textColor)
                .environment(\.colorScheme, desk.isLight ? .light : .dark)
        }
        .overlay { dockLayer }
        .task { open() }
        .onChanged(of: artwork.paperID) { _ in
            canvas.setPaper(artwork.paper)
            markDirty()
        }
        .onChanged(of: artwork.guide) { guide in
            canvas.setGuide(guide)
            markDirty()
        }
        .onChanged(of: artwork.title) { _ in markDirty() }
        .onChanged(of: artwork.copybook) { copybook in
            canvas.setCopybook(copybook)
            markDirty()
        }
        .onChanged(of: rubber) { canvas.setRubber($0) }
        // A panel hangs on a button of one layout: when the desk turns or folds into another, it
        // closes rather than open again later from somewhere else.
        .onChanged(of: tall) { _ in panel = nil }
        .onChanged(of: compact) { _ in panel = nil }
        .onChanged(of: session.ink.drying) { _ in canvas.setEvaporation(session.ink.evaporation) }
        .onChanged(of: scenePhase) { phase in
            if phase != .active { save() }
        }
        .fullScreenCover(isPresented: Binding(get: { replay != nil }, set: { if !$0 { replay = nil } })) {
            if let replay {
                PlaybackView(artwork: artwork, recording: replay) { self.replay = nil }
            }
        }
        .persistentSystemOverlays(.hidden)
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
        // The desk runs on under the bar and over the home indicator.
        .ignoresSafeArea(.container, edges: [.top, .bottom])
    }

    /// The dock, floating over the canvas and over the navigation bar too: where it runs up
    /// beside the title, the bar would otherwise take the touches meant for the inkstone.
    private var dockLayer: some View {
        GeometryReader { geo in
            let landscape = !compact && !tall && dockDownTheSide(in: geo.size)
            ZStack(alignment: landscape ? .trailing : .bottom) {
                Color.clear.allowsHitTesting(false)
                Group {
                    if tall {
                        tallDock(width: geo.size.width, height: folded ? geo.size.height / 2 - Self.creaseGap : nil)
                    } else if compact {
                        phoneDock(size: geo.size)
                    } else {
                        dock(landscape: landscape, size: CGSize(width: geo.size.width, height: geo.size.height - topClearance))
                            .padding(.top, landscape ? topClearance : 0)
                    }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { dockFrame = $0 }
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { deskSize = $0 }
        .background { HingeReader(partlyOpen: $hingeBent) }
        .background { ScreenCornerReader(radius: $screenCorner).ignoresSafeArea() }
        .animation(.spring(duration: 0.45, bounce: 0.12), value: folded)
        .ignoresSafeArea(.container, edges: [.top, .bottom])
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
                        LiveLoadGauge(meter: session.meter, color: inkColor)
                        paperCorner(landscape: true).frame(width: min(130, left * 0.36))
                    }
                }
                .frame(width: left)
                brushDock
                    .frame(width: brushWidth, alignment: .leading)
                    .padding(.trailing, -padding)
                    .touchesInside()
            }
            if height != nil { Spacer(minLength: 0) }
        }
        .padding(padding)
        .frame(width: width - 24, height: height.map { $0 - 12 })
        .dockSurface(radius: DisplayCorner.dock(screen: screenCorner), fallback: corner, light: desk.isLight)
        .environment(\.colorScheme, desk.isLight ? .light : .dark)
        .padding([.horizontal, .bottom], 12)
    }

    /// The bar's buttons, on the Duo's upright dock: back, undo and redo to the left, the rest to
    /// the right, each opening its panel from where it stands.
    private var tallButtons: some View {
        HStack(spacing: 0) {
            tallButton("返回作品集", "chevron.left") {
                save()
                onClose()
            }
            tallButton("撤销", "arrow.uturn.backward", enabled: canvas.canUndo) {
                canvas.undo()
                markDirty()
            }
            tallButton("重做", "arrow.uturn.forward", enabled: canvas.canRedo) {
                canvas.redo()
                markDirty()
            }
            Spacer(minLength: 8)
            if canvas.isZoomed {
                tallButton("还原缩放", "arrow.down.right.and.arrow.up.left") { canvas.resetZoom() }
            }
            tallButton("分享或保存图片", "square.and.arrow.up") { panel = .share }
                .background { ShareAnchor(anchor: shareAnchor) }
                .popover(isPresented: panelBinding(.share, shown: tall)) { sharePanel }
            tallButton("书写回放", "play.circle", enabled: canvas.canReplay) {
                save()
                replay = canvas.recording
            }
            tallButton("换一张新纸", "doc.badge.plus") { confirmingClear = true }
                .modifier(clearConfirmation)
            tallButton("字帖：铺一张图片照着写", "photo") { panel = .copybook }
                .popover(isPresented: panelBinding(.copybook, shown: tall)) { copybookPanel }
            tallButton("书桌：桌面材质", "square.stack.3d.down.right") { panel = .desk }
                .popover(isPresented: panelBinding(.desk, shown: tall)) { DeskPanel().panelBackground() }
            tallButton("笔：压感灵敏度、防抖", "pencil.tip") { panel = .pen }
                .popover(isPresented: panelBinding(.pen, shown: tall)) { PenPanel(session: session).panelBackground() }
        }
        .padding(.top, -4)
    }

    private func tallButton(_ label: LocalizedStringKey, _ symbol: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(desk.textColor.opacity(enabled ? 0.9 : 0.28))
                .frame(width: 46, height: 44)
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
        let height = size.height - topClearance
        // How much each dock takes, as dock(landscape:size:) lays it out, margins included.
        let sideBowl = sideBowl(height: size.height - topClearance)
        // Too short a screen for the dock down the side: along the bottom it goes.
        guard sideBowl >= 64 else { return false }
        let side = sideBowl + 52 + 12
        let across = size.width - 24 - 28 - 250 - 24 - 6 * 12 - 10
        let bottomBowl = max(72, min(170, across / 2.7))
        let bottom = max(bottomBowl + 64, bottomBowl + 30 + 28, brushHeight + 28) + 12
        /// The sheet's area fitted into a free space, 16 clear of its edges as the canvas does.
        func shown(_ w: CGFloat, _ h: CGFloat) -> CGFloat {
            let fw = max(0, min(w - 32, (h - 32) * aspect))
            return fw * fw / aspect
        }
        return shown(size.width - side, height) > shown(size.width, height - bottom)
    }

    /// The bowls' size down the side, in a space `height` tall: a sixth of it, or less where the
    /// two bowls, the gauge, the brushes, the paper (about 0.7 of a bowl, and its label) and the
    /// gaps, padding and margins would not fit otherwise.
    private func sideBowl(height: CGFloat) -> CGFloat {
        let fixed: CGFloat = 24 + 28 + 22 + 6 * 10 + 20
        return min(176, height * 0.165, (height - fixed - brushHeight) / 2.71)
    }

    /// What covers the canvas's edges, in screen terms (leading is the left edge): the bar
    /// where it takes the top, and the dock along the bottom or down one side.
    private var sheetInsets: EdgeInsets {
        var insets = EdgeInsets(top: topClearance, leading: 0, bottom: 0, trailing: 0)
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
        Button { panel = .copybook } label: { Label("字帖", systemImage: "photo") }
        Button { panel = .desk } label: { Label("桌面", systemImage: "square.stack.3d.down.right") }
        Button { panel = .pen } label: { Label("笔：压感灵敏度、防抖", systemImage: "pencil.tip") }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        // On the Duo held upright the buttons are on the dock instead; only the title stays.
        if !tall {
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
                markDirty()
            } label: {
                Label("撤销", systemImage: "arrow.uturn.backward")
            }
            .disabled(!canvas.canUndo)
            Button {
                canvas.redo()
                markDirty()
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
            .background { if !compact && !tall && !barInColumn { ShareAnchor(anchor: shareAnchor) } }
            .popover(isPresented: panelBinding(.share, shown: !compact && !tall && !barInColumn)) { sharePanel }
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
                    .modifier(ClearConfirmation(shown: barInColumn ? .constant(false) : $confirmingClear) { changeSheet { canvas.clear() } })
                Button { panel = .copybook } label: { Label("字帖：铺一张图片照着写", systemImage: "photo") }
                    .popover(isPresented: panelBinding(.copybook, shown: !barInColumn)) { copybookPanel }
                Button { panel = .desk } label: { Label("书桌：桌面材质", systemImage: "square.stack.3d.down.right") }
                    .popover(isPresented: panelBinding(.desk, shown: !barInColumn)) { DeskPanel().panelBackground() }
                Button { panel = .pen } label: { Label("笔：压感灵敏度、防抖", systemImage: "pencil.tip") }
                    .popover(isPresented: panelBinding(.pen, shown: !barInColumn)) { PenPanel(session: session).panelBackground() }
            }
        }
    }

    /// Where the bar's panels hang while its buttons stand in the column down the right: a spot
    /// at the desk's right edge, beside the column, each panel on a view of its own (two popovers
    /// on one view do not both present).
    private var columnAnchors: some View {
        ZStack {
            ShareAnchor(anchor: shareAnchor)
                .popover(isPresented: panelBinding(.share), arrowEdge: .trailing) { sharePanel }
            Color.clear.popover(isPresented: panelBinding(.copybook), arrowEdge: .trailing) { copybookPanel }
            Color.clear.popover(isPresented: panelBinding(.desk), arrowEdge: .trailing) { DeskPanel().panelBackground() }
            Color.clear.popover(isPresented: panelBinding(.pen), arrowEdge: .trailing) { PenPanel(session: session).panelBackground() }
            Color.clear.modifier(clearConfirmation)
        }
        .frame(width: 1, height: 1)
        .allowsHitTesting(false)
    }

    private var sharePanel: some View {
        SharePanel(canvas: canvas, title: artwork.title, hasGuides: artwork.guide.style != .none,
                   hasCopybook: artwork.copybook?.isHidden == false && canvas.hasCopybookImage) { url in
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

    private var sheet: some View {
        let insets = sheetInsets
        return PaperCanvas(controller: canvas, brush: session.brushState, insets: insets)
            .opacity(sheetHidden ? 0 : 1)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                canvasFrame = $0
                onCanvasFrame(restFrame)
            }
            .onChanged(of: restFrame) { onCanvasFrame($0) }
            .overlay(alignment: .bottom) { if canvas.placingCopybook { placingBar.padding(.bottom, insets.bottom) } }
            .overlay(alignment: .top) {
                if dryShown {
                    dryNotice
                        .padding(.top, insets.top + 16)
                        .padding(.leading, insets.leading)
                        .padding(.trailing, insets.trailing)
                        .transition(.opacity.combined(with: .offset(y: -10)))
                }
            }
            .animation(.spring(duration: 0.3), value: dryShown)
    }

    /// Tells the writer the brush has no ink left on it. It takes no touches, so the pen can go
    /// on over it.
    private var dryNotice: some View {
        Text("笔上已经没有墨了，先去蘸墨吧")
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
    private func inkstone(side: CGFloat, rim: CGFloat) -> some View {
        InkstoneCanvas(brush: session.brushState, ink: session.ink, brushKind: session.brush)
            .frame(width: side, height: side)
            .overlay(alignment: .bottomTrailing) {
                rimButton("paintpalette", label: "墨：颜色、浓淡、风干速度") { panel = .ink }
                    .popover(isPresented: panelBinding(.ink)) { InkPanel(session: session).panelBackground() }
                    .offset(x: rim, y: 4)
            }
    }

    /// 清水盂：把笔伸进去涮动洗笔，水浑了点右下角换水。
    private func waterBowl(side: CGFloat, rim: CGFloat) -> some View {
        InkstoneCanvas(brush: session.brushState, ink: session.ink, brushKind: session.brush, water: true, epoch: session.waterEpoch)
            .frame(width: side, height: side)
            .overlay(alignment: .bottomTrailing) {
                rimButton("arrow.triangle.2.circlepath", label: "换一盂清水") { session.changeWater() }
                    .offset(x: rim, y: 4)
            }
    }

    /// The tools, on a floating glass dock: down the right in landscape, along the bottom in
    /// portrait. Inkstone and water bowl are the same size; the paper settings come last.
    private func dock(landscape: Bool, size: CGSize) -> some View {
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
            LiveLoadGauge(meter: session.meter, color: inkColor, vertical: !landscape)
                .frame(width: landscape ? nil : gaugeWidth, height: landscape ? nil : bowl)
                .padding(.top, landscape ? 6 : 0)
            Spacer(minLength: 0)
            if landscape {
                brushDock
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
                brushDock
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
        .dockSurface(radius: DisplayCorner.dock(screen: screenCorner), fallback: corner, light: desk.isLight)
        .environment(\.colorScheme, desk.isLight ? .light : .dark)
        .padding(landscape ? EdgeInsets(top: 12, leading: 0, bottom: 12, trailing: 12) : EdgeInsets(top: 0, leading: 12, bottom: 12, trailing: 12))
    }

    /// The iPhone's dock, along the bottom: the two bowls side by side, the gauge and the paper
    /// under them, and the brushes down the right.
    private func phoneDock(size: CGSize) -> some View {
        let corner: CGFloat = 28
        let brushWidth: CGFloat = 178
        let left = max(120, size.width - 24 - 24 - brushWidth - 10)
        let bowl = (left - 10) / 2
        return HStack(alignment: .center, spacing: 10) {
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    inkstone(side: bowl, rim: 2)
                    waterBowl(side: bowl, rim: 2)
                }
                LiveLoadGauge(meter: session.meter, color: inkColor)
                paperCorner(landscape: true).frame(width: left * 0.66)
            }
            .frame(width: left)
            brushDock
                .frame(width: brushWidth, alignment: .leading)
                .padding(.trailing, -12)
                .touchesInside()
        }
        .padding(12)
        .frame(width: size.width - 24)
        .dockSurface(radius: DisplayCorner.dock(screen: screenCorner), fallback: corner, light: desk.isLight)
        .environment(\.colorScheme, desk.isLight ? .light : .dark)
        .padding([.horizontal, .bottom], 12)
    }

    private var brushDock: some View {
        // Bigger brushes where the screen has the room.
        let dockScale: CGFloat = compact ? 0.8 : UIScreen.main.bounds.height > 950 || UIScreen.main.bounds.width > 1300 ? 1.3 : 1.1
        return BrushDock(session: session, meter: session.meter, scale: dockScale) { kind in
            if session.erasing {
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
            if session.erasing { panel = .eraser } else { session.erasing = true }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if !compact { brushHeight = $0 } }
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
        .popover(isPresented: panelBinding(.paper)) {
            PaperPanel(artwork: $artwork) { width, height in
                panel = nil
                changeSheet {
                    artwork.widthCM = width
                    artwork.heightCM = height
                    canvas.layOut(widthCM: width, heightCM: height, ink: nil)
                }
            }
            .panelBackground(scrolls: true)
        }
    }

    /// Lays a new sheet with `lay`, crumpling the old one into the waste-paper basket on the way.
    private func changeSheet(_ lay: @escaping () -> Void) {
        let scale = UIScreen.main.scale
        let side = { (r: CGRect) in Int(max(r.width, r.height) * scale) }
        guard !reduceMotion, swap == nil, let from = canvas.sheetFrame,
              let old = canvas.picture(guides: true, maxSide: side(from)) else {
            lay()
            canvas.resetZoom()
            markDirty()
            return
        }
        // Along the bottom in portrait, the dock: the basket stands on it.
        let portrait = dockFrame.width > dockFrame.height
        let next = PaperSwap(old: old, fresh: nil, from: from, to: from, floor: portrait ? dockFrame.minY : nil)
        swap = next
        sheetHidden = true
        Task {
            // The old sheet's picture is up first, then the sheet under it is changed: the
            // emptied sheet is never seen flat.
            try? await Task.sleep(for: .seconds(0.05))
            lay()
            canvas.resetZoom()
            markDirty()
            if let to = canvas.sheetFrame {
                swap?.to = to
                swap?.fresh = canvas.picture(guides: true, maxSide: side(to))
            }
            // Shown a little before the picture over it starts to fade, so it has drawn by then.
            try? await Task.sleep(for: .seconds(SwapTiming.reveal - 0.25))
            sheetHidden = false
            canvas.redraw()
            try? await Task.sleep(for: .seconds(SwapTiming.total - SwapTiming.reveal + 0.2))
            if swap?.id == next.id { swap = nil }
        }
    }

    /// Whether `which` is open, for the popover hung on one view; `shown` false leaves it to another.
    private func panelBinding(_ which: Panel, shown: Bool = true) -> Binding<Bool> {
        Binding(get: { shown && panel == which }, set: { if !$0, panel == which { panel = nil } })
    }

    // MARK: Loading & saving

    private func open() {
        canvas.setPaper(artwork.paper)
        canvas.setGuide(artwork.guide)
        canvas.setEvaporation(session.ink.evaporation)
        canvas.layOut(widthCM: artwork.widthCM, heightCM: artwork.heightCM, ink: store.loadInk(for: artwork),
                      fine: store.loadFine(for: artwork), recording: store.loadRecording(for: artwork))
        canvas.setCopybook(artwork.copybook)
        canvas.setCopybookImage(store.loadCopybook(for: artwork))
        canvas.onCopybook = { artwork.copybook = $0 }
        canvas.onStrokeEnd = { markDirty() }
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

    private func markDirty() {
        // The demo writes over whichever work is open: that is never to be kept.
        if ProcessInfo.processInfo.arguments.contains("-demo") { return }
        dirty = true
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(10))
            // Export settles the ink and closes the undo step. A long stroke can still
            // be down when the preceding edit's timer fires. A cancelled or dry stroke
            // may never mark the work dirty again, so keep the pending save alive.
            while !Task.isCancelled && canvas.hasDrawingTouch {
                try? await Task.sleep(for: .milliseconds(250))
            }
            if !Task.isCancelled { save() }
        }
    }

    private func save() {
        saveTask?.cancel()
        guard dirty, let export = canvas.export() else {
            if dirty { store.update(artwork) }
            return
        }
        dirty = false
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
