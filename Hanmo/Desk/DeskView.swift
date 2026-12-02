import SwiftUI

/// The writing desk seen from above: felt and paper on the left, the four treasures on the right.
struct DeskView: View {
    @EnvironmentObject private var store: ArtworkStore
    @Environment(\.scenePhase) private var scenePhase
    @State var artwork: Artwork
    let onClose: () -> Void

    @StateObject private var session = DeskSession()
    @AppStorage("deskMaterial") private var materialID = "walnut"
    private var desk: DeskMaterial { DeskMaterial.find(materialID) }
    @StateObject private var canvas = CanvasController()

    private enum Panel: Identifiable {
        case brush, ink, paper, desk
        var id: Self { self }
    }
    @State private var panel: Panel?
    @State private var dirty = false
    @State private var saveTask: Task<Void, Never>?
    @State private var confirmingClear = false

    private var inkColor: Color { session.ink.color.rgb.color }

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width >= geo.size.height
            let pad: CGFloat = 12
            ZStack {
                WoodSurface().ignoresSafeArea()
                if landscape {
                    let column = min(250, max(208, geo.size.width * 0.18))
                    HStack(spacing: 14) {
                        sheet
                        VStack(spacing: 10) {
                            toolbar
                            title
                            inkstone(side: min(column, geo.size.height * 0.3))
                            LoadGauge(load: session.loadDisplay, color: inkColor)
                                .padding(.horizontal, 6)
                            sideRow(width: column)
                            Spacer(minLength: 0)
                            brushDock
                                .frame(maxWidth: .infinity, alignment: .trailing)
                                .padding(.trailing, -pad)
                            Spacer(minLength: 0)
                        }
                        .frame(width: column)
                    }
                    .padding(pad)
                } else {
                    VStack(spacing: 12) {
                        sheet
                        HStack(alignment: .center, spacing: 14) {
                            inkstone(side: 230)
                            VStack(spacing: 10) {
                                toolbar
                                title
                                LoadGauge(load: session.loadDisplay, color: inkColor)
                                sideRow(width: 260)
                            }
                            .frame(maxWidth: 260)
                            Spacer(minLength: 0)
                            brushDock.padding(.trailing, -pad)
                        }
                        .frame(height: 290)
                    }
                    .padding(pad)
                }
            }
        }
        .task { open() }
        .onChange(of: artwork.paperID) { _, _ in
            canvas.setPaper(artwork.paper)
            markDirty()
        }
        .onChange(of: artwork.guide) { _, guide in
            canvas.setGuide(guide)
            markDirty()
        }
        .onChange(of: artwork.title) { _, _ in markDirty() }
        .onChange(of: session.ink.drying) { _, _ in canvas.setEvaporation(session.ink.evaporation) }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { save() }
        }
        .persistentSystemOverlays(.hidden)
    }

    // MARK: Pieces

    private var toolbar: some View {
        HStack(spacing: 0) {
            DeskButton(symbol: "chevron.left", label: "返回作品集") {
                save()
                onClose()
            }
            Spacer(minLength: 4)
            DeskButton(symbol: "arrow.uturn.backward", label: "撤销", enabled: canvas.canUndo) {
                canvas.undo()
                markDirty()
            }
            Spacer(minLength: 4)
            DeskButton(symbol: "doc", label: "换一张新纸") { confirmingClear = true }
                .confirmationDialog("换一张新纸？当前字迹会被清空", isPresented: $confirmingClear, titleVisibility: .visible) {
                    Button("换新纸", role: .destructive) {
                        canvas.clear()
                        markDirty()
                    }
                    Button("取消", role: .cancel) {}
                }
            Spacer(minLength: 4)
            DeskButton(symbol: "square.stack.3d.down.right", label: "书桌：桌面材质、毛毡颜色") { panel = .desk }
                .popover(isPresented: panelBinding(.desk)) { DeskPanel().presentationBackground(.thickMaterial) }
        }
        .frame(height: 44)
    }

    private var title: some View {
        TextField("作品名", text: $artwork.title)
            .font(.system(size: 16, weight: .semibold, design: .serif))
            .multilineTextAlignment(.center)
            .foregroundStyle(desk.textColor)
            .tint(desk.textColor)
            .shadow(color: desk.textShadow, radius: 1, y: 1)
            .frame(height: 24)
    }

    private var sheet: some View {
        ZStack(alignment: .topTrailing) {
            FeltMat()
            PaperCanvas(controller: canvas, brush: session.brushState)
                .clipShape(RoundedRectangle(cornerRadius: 5))
            if canvas.isZoomed {
                DeskButton(symbol: "arrow.down.right.and.arrow.up.left", label: "还原缩放") { canvas.resetZoom() }
                    .padding(8)
            }
        }
    }

    /// 砚台
    private func inkstone(side: CGFloat) -> some View {
        InkstoneCanvas(brush: session.brushState, ink: session.ink, brushKind: session.brush)
            .frame(width: side, height: side)
    }

    /// 墨锭
    private var inkStick: some View {
        Button {
            panel = .ink
        } label: {
            VStack(spacing: 5) {
                InkStick(color: inkColor).frame(width: 26, height: 64)
                DeskLabel(text: "墨")
            }
            .frame(minWidth: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("墨：颜色、浓淡、风干速度")
        .popover(isPresented: panelBinding(.ink)) { InkPanel(session: session).presentationBackground(.thickMaterial) }
    }

    /// 清水盂：把笔伸进去涮动洗笔，水浑了点「换水」。
    private func waterBowl(side: CGFloat) -> some View {
        VStack(spacing: 2) {
            InkstoneCanvas(brush: session.brushState, ink: session.ink, brushKind: session.brush, water: true, epoch: session.waterEpoch)
                .frame(width: side, height: side)
            Button {
                session.changeWater()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 10, weight: .semibold))
                    DeskLabel(text: "换清水")
                }
                .foregroundStyle(desk.textColor.opacity(0.65))
                .frame(minWidth: 80, minHeight: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("换一盂清水")
        }
    }

    /// 清水、墨锭、纸
    private func sideRow(width: CGFloat) -> some View {
        HStack(alignment: .center, spacing: 8) {
            waterBowl(side: min(150, width * 0.58))
            VStack(spacing: 8) {
                inkStick
                paperCorner.frame(height: 62)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var brushDock: some View {
        // Bigger brushes where the screen has the room.
        let dockScale: CGFloat = UIScreen.main.bounds.height > 950 || UIScreen.main.bounds.width > 1300 ? 1.4 : 1.15
        return BrushDock(session: session, scale: dockScale) { kind in
            if session.brush.id == kind.id {
                panel = .brush
            } else {
                session.brush = kind
            }
        }
        .popover(isPresented: panelBinding(.brush), arrowEdge: .trailing) { BrushPanel(session: session).presentationBackground(.thickMaterial) }
    }

    private var paperCorner: some View {
        Button {
            panel = .paper
        } label: {
            VStack(spacing: 4) {
                PaperStack(paper: artwork.paper)
                DeskLabel(text: "\(Int(artwork.widthCM))×\(Int(artwork.heightCM))")
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("纸：纸质、尺寸、辅助线")
        .popover(isPresented: panelBinding(.paper)) {
            PaperPanel(artwork: $artwork) { width, height in
                artwork.widthCM = width
                artwork.heightCM = height
                canvas.layOut(widthCM: width, heightCM: height, ink: nil)
                panel = nil
                markDirty()
            }
            .presentationBackground(.thickMaterial)
        }
    }

    private func panelBinding(_ which: Panel) -> Binding<Bool> {
        Binding(get: { panel == which }, set: { if !$0, panel == which { panel = nil } })
    }

    // MARK: Loading & saving

    private func open() {
        canvas.setPaper(artwork.paper)
        canvas.setGuide(artwork.guide)
        canvas.setEvaporation(session.ink.evaporation)
        canvas.layOut(widthCM: artwork.widthCM, heightCM: artwork.heightCM, ink: store.loadInk(for: artwork))
        canvas.onStrokeEnd = { markDirty() }
        if ProcessInfo.processInfo.arguments.contains("-demo") { canvas.view?.runDemo() }
    }

    private func markDirty() {
        dirty = true
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(10))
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
        store.saveInk(export.ink, thumbnail: export.thumbnail, for: artwork)
    }
}
