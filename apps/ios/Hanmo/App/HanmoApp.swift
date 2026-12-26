import StoreKit
import SwiftUI

@main
struct HanmoApp: App {
    @UIApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @StateObject private var store = ArtworkStore()
    @StateObject private var pro = ProStore()
    @Environment(\.scenePhase) private var phase

    init() {
        #if DEBUG
        SampleBaker.runIfAsked()
        #endif
        // AirPayment: report purchases that finish outside the buy flow.
        PurchaseReporter.start()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(pro)
                // Syncing runs only while it is both paid for and asked for.
                .onChanged(of: pro.cloudOn) { store.setCloud($0) }
                // Coming back to the app: see what the other devices have done meanwhile.
                .onChanged(of: phase) { now in
                    if now == .active {
                        store.sync()
                        Task { await pro.refresh() }
                    }
                }
        }
    }
}

/// Where each work's thumbnail sits on screen, and where the desk's canvas does, so a sheet
/// can fly from one to the other.
final class ThumbnailFrames: ObservableObject {
    var rects: [UUID: CGRect] = [:]
    var canvas: CGRect = .zero
    /// The work whose sheet is in flight; its thumbnail is hidden meanwhile.
    @Published var flying: UUID?
}

struct RootView: View {
    @EnvironmentObject private var store: ArtworkStore
    @State private var open: Artwork?
    @StateObject private var frames = ThumbnailFrames()

    /// The sheet shown on its own while it travels between the gallery and the desk.
    @State private var hero: Artwork?
    /// True with the sheet at its place on the desk, false at its thumbnail.
    @State private var expanded = false
    @State private var deskShown = false
    @State private var heroImage: UIImage?
    @State private var heroOpacity = 1.0

    @Environment(\.requestReview) private var requestReview

    var body: some View {
        ZStack {
            GalleryView(frames: frames) { present($0) }
            if let work = open {
                // The desk and its tools only fade; the sheet is what moves.
                DeskView(artwork: work, onCanvasFrame: { frames.canvas = $0 }) { dismiss(work.id) }
                    .id(work.id)
                    // Nothing inside the desk takes part in the flight's animation.
                    .transaction { $0.animation = nil }
                    .opacity(deskShown ? 1 : 0)
                    .allowsHitTesting(deskShown)
                    .zIndex(1)
            }
            // Thumbnails and the canvas say where they are on the screen, so the flight is
            // drawn over the whole of it.
            GeometryReader { geo in
                if let work = hero {
                    // Laid out once at its size on the desk and only ever transformed, so the
                    // flight is a plain scale and move.
                    let full = sheetRect(work, in: geo.size)
                    let small = thumbRect(work, in: geo.size)
                    let rect = expanded ? full : small
                    let k = rect.width / max(full.width, 1)
                    Group {
                        if let heroImage {
                            Image(uiImage: heroImage).resizable()
                        } else {
                            work.paper.tint.color
                        }
                    }
                    .frame(width: full.width, height: full.height)
                    .clipShape(RoundedRectangle(cornerRadius: expanded ? 0 : 6 / max(k, 0.01), style: .continuous))
                    .scaleEffect(k)
                    .position(x: rect.midX, y: rect.midY)
                    .opacity(heroOpacity)
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .zIndex(2)
        }
        .onChanged(of: open?.id) { store.editing = $0 }
        .onAppear {
            Perf.watchMainThread()
            // Launch argument for UI checks: open (or create) a sheet straight away.
            if ProcessInfo.processInfo.arguments.contains("-openDesk") {
                // `-shotWork <id>` picks the work, for the store screenshots.
                let wanted = UserDefaults.standard.string(forKey: "shotWork").flatMap(UUID.init(uuidString:))
                open = store.works.first { $0.id == wanted } ?? store.works.first ?? store.create(title: "试笔", paperID: "sheng", size: PaperSize.presets[1], guide: GuideConfig())
                deskShown = true
            }
        }
    }

    /// Where the sheet lies on the desk at rest: fitted into the canvas, as the canvas does it.
    private func sheetRect(_ work: Artwork, in size: CGSize) -> CGRect {
        let canvas = frames.canvas.width > 1 ? frames.canvas : CGRect(origin: .zero, size: size)
        let box = canvas.insetBy(dx: 16, dy: 16)
        let aspect = CGFloat(work.widthCM / work.heightCM)
        let w = min(box.width, box.height * aspect)
        return CGRect(x: box.midX - w / 2, y: box.midY - w / aspect / 2, width: w, height: w / aspect)
    }

    private func thumbRect(_ work: Artwork, in size: CGSize) -> CGRect {
        if let rect = frames.rects[work.id], rect.width > 1 { return rect }
        // Not in the gallery yet (just created): a small sheet in the middle.
        let aspect = CGFloat(work.widthCM / work.heightCM)
        let w = min(size.width, size.height) * 0.2
        return CGRect(x: size.width / 2 - w / 2, y: size.height / 2 - w / aspect / 2, width: w, height: w / aspect)
    }

    /// Launch argument for looking at the transition frame by frame.
    private var slow: Double { ProcessInfo.processInfo.arguments.contains("-slowTransitions") ? 12 : 1 }

    private func present(_ work: Artwork) {
        guard open == nil, hero == nil else { return }
        // A couplet is three sheets: the desk just fades in, on its first line.
        if work.couplet != nil {
            open = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                withAnimation(.easeOut(duration: 0.25)) { deskShown = true }
            }
            return
        }
        expanded = false
        deskShown = false
        heroImage = store.thumbnail(for: work)
        heroOpacity = 1
        hero = work
        frames.flying = work.id
        open = work
        // Wait until the desk has been laid out and drawn once: it has to say where its canvas
        // is, and none of that first layout may be caught up in the animation.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            withAnimation(.spring(duration: 0.5 * slow, bounce: 0.14), lasting: 0.5 * slow) {
                expanded = true
            } completion: {
                withAnimation(.easeOut(duration: 0.18), lasting: 0.18) {
                    heroOpacity = 0
                } completion: {
                    hero = nil
                }
                frames.flying = nil
            }
            withAnimation(.easeOut(duration: 0.26 * slow).delay(0.2 * slow)) { deskShown = true }
        }
    }

    private func dismiss(_ id: UUID) {
        guard hero == nil else { return }
        // The work as saved on the way out: its picture and proportions may have changed.
        guard let work = store.works.first(where: { $0.id == id }), work.couplet == nil else {
            withAnimation(.easeOut(duration: 0.22)) { deskShown = false } completion: {
                open = nil
                askForReview()
            }
            return
        }
        expanded = true
        heroImage = store.thumbnail(for: work)
        heroOpacity = 1
        hero = work
        frames.flying = id
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            withAnimation(.easeOut(duration: 0.16)) { deskShown = false }
            withAnimation(.spring(duration: 0.5, bounce: 0.1), lasting: 0.5) {
                expanded = false
            } completion: {
                open = nil
                hero = nil
                frames.flying = nil
                askForReview()
            }
        }
    }

    /// Back at the gallery with a sheet put away: the pause in which a rating may be asked for.
    private func askForReview() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            // Still at the gallery, with nothing on its way to the desk.
            guard open == nil, hero == nil, ReviewPrompt.claim() else { return }
            requestReview()
        }
    }
}
