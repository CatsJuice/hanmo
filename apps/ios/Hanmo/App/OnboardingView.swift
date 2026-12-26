import CoreMotion
import SwiftUI

/// The first thing a new user sees: "Hanmo" written across a white page with a brush, begun
/// close up and drawn back from as it goes, the word kept in the middle of the screen all the
/// while. When it is written the sample works come up in grey across the top, behind a white
/// rise, with a line about the app and the way on along the foot. Starting leads on to
/// a sheet to try the brush and the seal on, then to what 翰墨 Pro is, for someone who has not
/// bought it, and from there into the app.
struct OnboardingView: View {
    let done: () -> Void

    /// The sample works have come up behind the word: before it is all written.
    @State private var walled = false
    /// The word is written, and the seal is coming down under it.
    @State private var stamping = false
    /// The seal has left its print.
    @State private var printed = false
    /// The word is written and sealed: the line about the app and the way on come up.
    @State private var shown = false
    /// The window's safe area, read as the page comes up and whenever its size changes: never
    /// while the page is being worked out, which asks the window to lay itself out in the
    /// middle of that.
    @State private var safe = EdgeInsets()
    /// The second page: a sheet to try the brush and the seal on.
    @State private var trying = false
    /// The last page: what Pro is, with a way past it.
    @State private var offering = false
    /// The last page has come up: it follows the one before it out by a moment.
    @State private var offered = false
    /// The stone is over its place, about to be pressed.
    @State private var hovering = false
    /// The sample works' thumbnails, put together off to one side: not needed until the
    /// word is written.
    @State private var strip: UIImage?
    /// The first page is being left: what stands on it goes.
    private var away: Bool { trying || offering }
    /// The first page has been left: another is in its place.
    private var gone: Bool { trying || offering }
    @State private var leaving = false
    /// One page is being taken up off the next: a picture of it as it was, and the corner
    /// it is taken up by.
    @State private var peel: (page: UIImage, corner: Int)?
    @EnvironmentObject private var pro: ProStore
    @Environment(\.accessibilityReduceMotion) private var still

    static let ink = Color(red: 0.035, green: 0.035, blue: 0.04)

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                Color.white

                page(size: size)

                Group {
                    VStack(spacing: 22) {
                        Text("蘸墨、落笔、风干，如在案前")
                            .font(.system(size: 16, design: .serif))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                        Button(action: start) {
                            Text("开始书写")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(minWidth: 220, minHeight: 54)
                                .padding(.horizontal, 28)
                                .background(Capsule().fill(Self.ink))
                        }
                        .buttonStyle(.plain)
                    }
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, max(safe.bottom, 20) + 27)
                    .opacity(shown ? 1 : 0)
                    .offset(y: shown ? 0 : 14)
                    .allowsHitTesting(shown)
                }
                // The first page draws back and goes out of focus as it leaves, and the second
                // comes up into its place from just below: one handing over to the other, rather
                // than two pages fading through each other where they stand.
                .opacity(away ? 0 : 1)
                .scaleEffect(away ? 0.94 : 1)
                .blur(radius: away ? 10 : 0)
                .offset(y: away ? -size.height * 0.05 : 0)
                .allowsHitTesting(!away)

                if trying {
                    OnboardingTrial(safe: safe, next: offer)
                        .transition(.opacity)
                }

                if offering {
                    PaywallView(notNow: leave)
                        // Clear of the marks and the way past, which lie across the top: where
                        // the screen is too short to keep the page in the middle, as on the
                        // outside of a Duo, its heading would otherwise run under them.
                        .padding(.top, max(safe.top, 20) + 34)
                        .padding(.bottom, safe.bottom)
                        .opacity(offered ? 1 : 0)
                        .scaleEffect(offered ? 1 : 0.97)
                        .offset(y: offered ? 0 : size.height * 0.06)
                        .allowsHitTesting(offered)
                }

                // The way past the second page, in the corner of the screen.
                if offering {
                    Button(action: leave) {
                        Text("跳过")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .position(x: size.width - max(safe.trailing, 8) - 40,
                              y: max(safe.top, 20) + 30)
                    .opacity(offered ? 1 : 0)
                    .allowsHitTesting(offered)
                }

                // Where one is on the way through, over every page of it.
                StepDots(count: pro.isPro ? 2 : 3, at: offering ? 2 : trying ? 1 : 0)
                    .position(x: size.width / 2, y: max(safe.top, 20) + 16)
                    .opacity(shown ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .frame(width: size.width, height: size.height)
            .onChanged(of: size) { _ in safe = Self.safeArea() }
        }
        .ignoresSafeArea()
        // The page is white whatever the system is set to.
        // The status bar is left alone. Hidden for this page, it comes back as the page goes,
        // and the gallery underneath, laid out without it, drops by its height as it is shown.
        .environment(\.colorScheme, .light)
        // Faded out as one picture. Left to itself the fade is given to every layer on its
        // own, and the works show through the white that is meant to be thinning them.
        .compositingGroup()
        .opacity(leaving ? 0 : 1)
        .overlay {
            if let peel {
                PagePeel(page: peel.page, corner: peel.corner)
                    .ignoresSafeArea()
            }
        }
        .task {
            guard strip == nil else { return }
            strip = await Task.detached(priority: .utility) {
                // And the seal's print, while about it.
                _ = HeroStamp.print
                return SampleWall.strip()
            }.value
        }
        .onAppear {
            safe = Self.safeArea()
            Self.light(true)
            // The rest of the page waits for the word, which says when it is written.
            if still {
                printed = HeroStamp.print != nil
                withAnimation(.easeOut(duration: 0.3).delay(0.1)) {
                    walled = true
                    shown = true
                }
            }
        }
    }

    /// The page itself: the sample works in grey
    /// across the top behind a white rise, the word, and the seal's print under the end of
    /// it. Over that, and no part of the picture, the stone while it is being set.
    private func page(size: CGSize) -> some View {
        // The top of the white rise, where it is half way to solid, and how soft its edge is.
        let crest = size.height * 0.27
        let soft = size.height * 0.34
        let radius0 = max(size.width, size.height) * 1.25
        let seal = HeroWriting.place(HeroGlyphs.word.seal, in: size)
        let height = 0.92 * seal.scale
        return ZStack {
            do {
                ZStack {
                    Color.white
                    // Come up from a little larger, its columns settling one after another.
                    SampleWall(strip: strip, settled: walled)
                        .scaleEffect(walled ? 1 : 1.14)
                        // In grey: they are a ground for the word, not something to look at.
                        // Lifted too: without their colour the red and gold sheets go dark.
                        .saturation(0)
                        .brightness(0.1)
                    // Thinned with white: they are behind the page, not on it.
                    Color.white.opacity(0.5)
                    // Eased at both ends, not a straight ramp: a ramp's two corners read as lines.
                    RadialGradient(stops: [.init(color: .white, location: 0)] + (0...8).map { i in
                                       let t = CGFloat(i) / 8
                                       return .init(color: .white.opacity(1 - t * t * (3 - 2 * t)),
                                                    location: (radius0 - soft * (1 - t)) / radius0)
                                   },
                                   center: UnitPoint(x: 0.5, y: (crest + radius0 - soft / 2) / max(size.height, 1)),
                                   startRadius: 0, endRadius: radius0)
                    // The works are shown and hidden by a white cover over the lot. Fading the
                    // stack itself fades each layer of it on its own, the white that thins the
                    // works with them, and for a moment the works stand there at full strength.
                    Color.white.opacity(walled && !gone ? 0 : 1)
                        .animation(.easeInOut(duration: 0.6), value: gone)

                    Group {
                        HeroWriting(size: size, still: still, early: {
                            withAnimation(.easeOut(duration: 1.5)) { walled = true }
                        }, written: {
                            // Sealed, and then the rest; or the rest at once, where there is no seal.
                            if HeroStamp.possible { stamping = true } else { withAnimation(.easeOut(duration: 0.8)) { shown = true } }
                        })
                        if let print = HeroStamp.print {
                            // What the stone throws on the page while it is held over it.
                            RoundedRectangle(cornerRadius: height * 0.08)
                                .fill(.black.opacity(0.3))
                                .frame(width: height * print.aspect, height: height)
                                .scaleEffect(hovering ? 1.12 : 1.5)
                                .blur(radius: hovering ? height * 0.12 : height * 0.3)
                                .position(x: seal.at.x + height * 0.05, y: seal.at.y + height * 0.14)
                                .opacity(hovering && !printed ? 1 : 0)
                            Image(decorative: print.image, scale: 1)
                                .resizable()
                                .frame(width: height * print.aspect, height: height)
                                .position(seal.at)
                                .opacity(printed ? 1 : 0)
                        }
                    }
                    // The first page draws back and goes out of focus as it leaves, and the second
                    // comes up into its place from just below: one handing over to the other,
                    // rather than two pages fading through each other where they stand.
                    .opacity(away ? 0 : 1)
                    .scaleEffect(away ? 0.94 : 1)
                    .blur(radius: away ? 10 : 0)
                    .offset(y: away ? -size.height * 0.05 : 0)
                }
                // No bigger than the screen: the columns of works run on below it.
                .frame(width: size.width, height: size.height)
                .clipped()
            }

            if stamping {
                HeroStamp(at: seal.at, height: height, near: {
                    withAnimation(.easeOut(duration: 0.3)) { hovering = true }
                }, struck: {
                    printed = true
                    UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                }, done: {
                    // The stone is gone: the line about the app and the way on.
                    stamping = false
                    withAnimation(.easeOut(duration: 0.8)) { shown = true }
                })
            }
        }
        .allowsHitTesting(false)
    }

    private func start() {
        guard shown, !away, !leaving else { return }
        turn { trying = true }
    }

    /// From the sheet: someone who has Pro already goes straight in; anyone else is shown
    /// what it is first.
    private func offer() {
        guard !offering, !leaving else { return }
        if pro.isPro {
            leave()
        } else {
            turn {
                trying = false
                offering = true
                offered = true
            }
        }
    }

    private func leave() {
        guard !leaving else { return }
        // Before the page goes, not with it: the gallery underneath has turned dark, if dark
        // is what the system is set to, by the first frame in which any of it shows.
        Self.light(false)
        let took = turn { leaving = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + took, execute: done)
    }

    /// From one page to the next: the page that is up is taken off the next like a sheet of
    /// paper, by a corner, any of the four. What is taken up is a picture of the page as it
    /// stood, and the next is already in its place underneath. Says how long it takes.
    @discardableResult
    private func turn(_ change: @escaping () -> Void) -> Double {
        guard peel == nil else { return 0 }
        guard !still, let page = Self.picture() else {
            withAnimation(.easeInOut(duration: 0.3), change)
            return 0.3
        }
        peel = (page, Int.random(in: 0..<4))
        change()
        DispatchQueue.main.asyncAfter(deadline: .now() + PagePeel.takes) { peel = nil }
        return PagePeel.takes
    }

    /// The window as it stands, as a picture.
    private static func picture() -> UIImage? {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            guard let window = scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first else { continue }
            let format = UIGraphicsImageRendererFormat()
            format.scale = min(window.screen.scale, 2)
            format.opaque = true
            return UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
            }
        }
        return nil
    }

    /// The window's safe area. The page is laid over the whole screen from above, and is told
    /// of no safe area itself.
    private static func safeArea() -> EdgeInsets {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            guard let window = scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first else { continue }
            let i = window.safeAreaInsets
            return EdgeInsets(top: i.top, leading: i.left, bottom: i.bottom, trailing: i.right)
        }
        return EdgeInsets()
    }

    /// While the page is up the whole window is light, so that the clock and battery are dark
    /// on its white; nothing else in the app sets this.
    private static func light(_ on: Bool) {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows { window.overrideUserInterfaceStyle = on ? .light : .unspecified }
        }
    }

    /// Whether this launch starts with the welcome: for anyone who has not been through it,
    /// someone who had the app before there was one as much as someone new to it. Worked out
    /// once, at launch.
    static let wanted: Bool = {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-onboarding") { return true }
        if args.contains("-openDesk") { return false }
        return !UserDefaults.standard.bool(forKey: "onboarded")
    }()
}

/// How far through the welcome one is: a mark for every page, the one being looked at drawn
/// out long.
private struct StepDots: View {
    let count: Int
    let at: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(OnboardingView.ink.opacity(i == at ? 0.85 : 0.16))
                    .frame(width: i == at ? 20 : 6, height: 6)
            }
        }
        // On white of its own: the first page has the sample works behind it up here.
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Capsule().fill(.white.opacity(0.82)))
        .animation(.spring(duration: 0.45, bounce: 0.15), value: at)
        .accessibilityElement()
        .accessibilityValue(Text(verbatim: "\(at + 1) / \(count)"))
    }
}

/// "Hanmo" being written, as `HeroScript` has it. It is begun close up, the first stroke of
/// the H filling the screen, and drawn back from as the brush goes on, so that the whole word
/// is there at its proper size as the last stroke ends; and whatever is written so far is
/// kept in the middle of the screen, the page sliding under the brush.
private struct HeroWriting: View {
    let size: CGSize
    let still: Bool
    /// The word is getting on for half written, and the page has been drawn back from.
    let early: () -> Void
    /// The word is written.
    let written: () -> Void
    @State private var kept = HeroScript.Kept()
    @State private var clock = Clock()
    @State private var runs = HeroScript.Runs()
    @State private var gravity = HeroGravity()
    @State private var done = false

    /// The writing's own time. It goes on by what each frame took and no more than a frame
    /// should: while the app is starting a frame can be most of a second late, and by the
    /// wall's clock the first stroke would be over before it was ever seen.
    private final class Clock {
        private var last: Date?
        /// A wait before the brush comes down: the page is drawn from the moment the app is
        /// started, but for most of a second the system is still showing its own picture of
        /// the app coming forward, over whatever is drawn.
        private(set) var time = -1.0
        /// How much the last frame added to it.
        private(set) var step = 0.0
        var told = false
        var toldEarly = false

        func tick(_ date: Date) -> Double {
            step = last.map { min(1.0 / 30, max(0, date.timeIntervalSince($0))) } ?? 0
            time += step
            last = date
            return time
        }
    }

    /// Where a point of the writing is on the screen once the word is written, and how many
    /// points of the screen one of its measures is there.
    static func place(_ point: CGPoint, in size: CGSize) -> (at: CGPoint, scale: CGFloat) {
        let view = Track.over(size).view(at: .infinity)
        return (CGPoint(x: size.width / 2 + (point.x - view.middle.x) * view.scale,
                        y: size.height * 0.46 + (point.y - view.middle.y) * view.scale), view.scale)
    }

    private static let script = HeroScript.shared
    /// How many times its proper size the writing is begun at.
    private static let close: CGFloat = 6

    var body: some View {
        let track = Track.over(size)
        TimelineView(.animation(paused: done || still)) { line in
            let time = still ? .infinity : clock.tick(line.date)
            let _ = tell(time)
            // The ink that runs, runs down the page as it is held.
            let _ = still ? () : Self.script.run(runs, to: time, by: clock.step, down: gravity.down)
            let view = track.view(at: time)
            Canvas(rendersAsynchronously: false) { context, size in
                context.withCGContext { cg in
                    cg.translateBy(x: size.width / 2, y: size.height * 0.46)
                    cg.scaleBy(x: view.scale, y: view.scale)
                    cg.translateBy(x: -view.middle.x, y: -view.middle.y)
                    Self.script.draw(in: cg, at: time, color: (0.035, 0.035, 0.04), keeping: kept, runs: still ? nil : runs)
                }
            }
            // Ink on paper is made of the flat drawing: cockled, grainy, shining where wet.
            .layerEffect(ShaderLibrary.heroInk(.float2(size.width / 2, size.height * 0.46), .float(view.scale),
                                               .float2(view.middle.x, view.middle.y)),
                         maxSampleOffset: CGSize(width: 24, height: 24))
        }
        .accessibilityElement()
        .accessibilityLabel(Text(verbatim: HeroGlyphs.word.name))
        .accessibilityAddTraits(.isHeader)
        .allowsHitTesting(false)
        .onAppear { if !still { gravity.start() } }
        .onDisappear { gravity.stop() }
        .onChanged(of: done) { if $0 { gravity.stop() } }
    }

    /// Says when the word is written, and stops the page being drawn again once the last of
    /// the ink has stopped running. Not while the page is being worked out.
    private func tell(_ time: Double) {
        if time >= Self.script.duration * 0.42, !clock.toldEarly, time.isFinite {
            clock.toldEarly = true
            DispatchQueue.main.async(execute: early)
        }
        if time >= Self.script.duration + 0.15, !clock.told, time.isFinite {
            clock.told = true
            DispatchQueue.main.async(execute: written)
        }
        // On a page lying flat the ink only creeps: it is not waited for for ever.
        if runs.finished || time >= Self.script.settles * 4, !done, time.isFinite {
            DispatchQueue.main.async { done = true }
        }
    }

    /// Where the page is looked at from, moment by moment: worked out once for a size of
    /// screen, and smoothed, since what is written grows by jumps where the brush is lifted
    /// and set down somewhere else.
    private final class Track {
        private var scales: [CGFloat] = []
        private var middles: [CGPoint] = []
        private static let rate = 120.0
        private static var made: [String: Track] = [:]

        static func over(_ size: CGSize) -> Track {
            let key = "\(Int(size.width))x\(Int(size.height))"
            if let track = made[key] { return track }
            let track = Track(size)
            made = [key: track]
            return track
        }

        private init(_ size: CGSize) {
            let script = HeroWriting.script
            guard let whole = script.written.last, size.width > 1, size.height > 1 else { return }
            // The word at its proper size: most of the way across a narrow screen, no wider
            // than is comfortable on a broad one.
            let proper = min(0.8 * size.width / whole.width, 0.3 * size.height / whole.height, HeroGlyphs.word.most)
            let count = Int((script.duration + 2.2) * Self.rate)
            var scales = [CGFloat](repeating: proper, count: count)
            var middles = [CGPoint](repeating: CGPoint(x: whole.midX, y: whole.midY), count: count)
            for n in 0..<count {
                let time = Double(n) / Self.rate
                guard time < script.duration else { continue }
                let box = script.written[max(0, min(script.written.count - 1, script.reached(at: time) - 1))]
                let part = CGFloat(time / script.duration)
                // Drawn back from steadily, and never so close that what is written runs off.
                // Quickly: it is nearly at its proper size well before the word is half written.
                let near = proper * (1 + (HeroWriting.close - 1) * pow(1 - min(1, part / CGFloat(HeroScript.drawnBack)), 2.6))
                let fits = min(0.7 * size.width / max(box.width, 0.01), 0.46 * size.height / max(box.height, 0.01))
                scales[n] = pow(pow(near, -4) + pow(fits, -4), -0.25)
                middles[n] = CGPoint(x: box.midX, y: box.midY)
            }
            // Smoothed forwards and then back, which leaves it in step with the brush, and
            // heavily: the page glides under the brush and never follows its turns.
            let keep = CGFloat(exp(-1 / (Self.rate * 0.3)))
            func smooth(_ values: inout [CGFloat]) {
                for n in 1..<values.count { values[n] = values[n - 1] * keep + values[n] * (1 - keep) }
                for n in stride(from: values.count - 2, through: 0, by: -1) { values[n] = values[n + 1] * keep + values[n] * (1 - keep) }
            }
            var logs = scales.map { log($0) }, xs = middles.map(\.x), ys = middles.map(\.y)
            for _ in 0..<2 {
                smooth(&logs)
                smooth(&xs)
                smooth(&ys)
            }
            self.scales = logs.map { exp($0) }
            self.middles = zip(xs, ys).map { CGPoint(x: $0, y: $1) }
        }

        func view(at time: Double) -> (scale: CGFloat, middle: CGPoint) {
            guard let last = scales.indices.last else { return (1, .zero) }
            let at = max(0, time) * Self.rate
            guard at < Double(last) else { return (scales[last], middles[last]) }
            let n = Int(at), f = CGFloat(at - Double(n))
            return (scales[n] + (scales[n + 1] - scales[n]) * f,
                    CGPoint(x: middles[n].x + (middles[n + 1].x - middles[n].x) * f, y: middles[n].y + (middles[n + 1].y - middles[n].y) * f))
        }
    }
}

/// The sample works in columns, each starting somewhere else in the set so neighbours never
/// line up. Nothing in it moves.
private struct SampleWall: View {
    /// The samples' thumbnails as one picture. Handed in, not loaded here: under a layer
    /// effect a view is only drawn, and nothing it would do on appearing is done.
    let strip: UIImage?
    /// The columns are where they belong. Before that each is some way above it, one more
    /// than the next, so that as they come down they pass each other.
    let settled: Bool

    var body: some View {
        GeometryReader { geo in
            let gap: CGFloat = 14
            let count = max(3, Int(geo.size.width / 190))
            let width = (geo.size.width - gap * CGFloat(count - 1)) / CGFloat(count)
            HStack(alignment: .top, spacing: gap) {
                ForEach(0..<count, id: \.self) { c in
                    if let strip {
                        let round = width * strip.size.height / max(strip.size.width, 1)
                        let lead = (CGFloat(c) * 0.37).truncatingRemainder(dividingBy: 1)
                        VStack(spacing: 0) {
                            ForEach(0..<(2 + Int(geo.size.height / max(round, 1))), id: \.self) { _ in
                                Image(uiImage: strip).resizable().frame(width: width, height: round)
                            }
                        }
                        .offset(y: -lead * round - (settled ? 0 : 36 + 90 * (CGFloat(c) * 0.618).truncatingRemainder(dividingBy: 1)))
                        .frame(width: width, height: geo.size.height, alignment: .top)
                        .clipped()
                    } else {
                        Color.clear.frame(width: width)
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    /// The thumbnails the samples were baked with, one under the other with their corners
    /// rounded, drawn once into a single picture. They come straight from the app: the library
    /// need not have been set up yet.
    nonisolated static func strip() -> UIImage? {
        guard let samples = Bundle.main.url(forResource: "SampleWorks", withExtension: nil) else { return nil }
        let dirs = (try? FileManager.default.contentsOfDirectory(at: samples, includingPropertiesForKeys: nil)) ?? []
        let pictures = dirs.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { dir -> UIImage? in
            guard let image = UIImage(contentsOfFile: dir.appendingPathComponent("thumb.jpg").path),
                  image.size.width > 0, image.size.height > 0 else { return nil }
            return image
        }
        guard !pictures.isEmpty else { return nil }
        // As wide as a column is on the widest screens, so it is only ever scaled down.
        let width: CGFloat = 220, gap: CGFloat = 14
        let heights = pictures.map { (width * $0.size.height / $0.size.width).rounded() }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = false
        let size = CGSize(width: width, height: heights.reduce(0) { $0 + $1 + gap })
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            var y: CGFloat = 0
            for (picture, height) in zip(pictures, heights) {
                let rect = CGRect(x: 0, y: y, width: width, height: height)
                context.cgContext.saveGState()
                UIBezierPath(roundedRect: rect, cornerRadius: 7).addClip()
                picture.draw(in: rect)
                context.cgContext.restoreGState()
                y += height + gap
            }
        }
    }
}

/// Which way is down on the screen, from how the device is held.
private final class HeroGravity {
    private let manager = CMMotionManager()
    /// In the device's own axes, x to its right and y to its top, in g. Upright until told.
    private var pull = SIMD2<Double>(0, -1)

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        manager.deviceMotionUpdateInterval = 1.0 / 30
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let motion else { return }
            self?.pull = SIMD2(motion.gravity.x, motion.gravity.y)
        }
    }

    func stop() {
        if manager.isDeviceMotionActive { manager.stopDeviceMotionUpdates() }
    }

    /// On the screen as it is turned: x to the right, y down.
    var down: CGPoint {
        var turned = UIInterfaceOrientation.portrait
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            turned = scene.interfaceOrientation
            break
        }
        switch turned {
        case .portraitUpsideDown: return CGPoint(x: -pull.x, y: pull.y)
        case .landscapeRight: return CGPoint(x: -pull.y, y: -pull.x)
        case .landscapeLeft: return CGPoint(x: pull.y, y: pull.x)
        default: return CGPoint(x: pull.x, y: -pull.y)
        }
    }
}

/// A picture of a page, taken up off what is under it by a corner and rolled away across it.
private struct PagePeel: View {
    let page: UIImage
    /// 0 top left, 1 top right, 2 bottom left, 3 bottom right.
    let corner: Int
    @State private var began = Date()

    static let takes = 1.05

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            TimelineView(.animation) { line in
                let t = min(1, max(0, line.date.timeIntervalSince(began) / Self.takes))
                // Slow to come away, then quicker, and easing off as it goes over the edge.
                let progress = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
                Rectangle()
                    .fill(.white)
                    .frame(width: size.width, height: size.height)
                    .colorEffect(ShaderLibrary.pagePeel(.float2(size.width, size.height),
                                                        .float2(corner % 2 == 0 ? 0 : size.width, corner < 2 ? 0 : size.height),
                                                        .float(progress), .image(Image(uiImage: page))))
            }
        }
        .allowsHitTesting(false)
        .onAppear { began = Date() }
    }
}
