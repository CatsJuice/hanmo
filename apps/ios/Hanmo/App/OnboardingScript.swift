import CoreGraphics
import Foundation

/// The welcome's "Hanmo", written with a brush as the page comes up, in the letters of a
/// script face (`HeroGlyphs`): where the brush goes, and how its ink gives out on the way. One dip does for the whole
/// word, so the H is black and wet, wet enough to run a little, and the last letters are
/// grey and broken, the hairs leaving paper between them.
///
/// Measured in the height of a small letter: the line the letters stand on is y = 0, their
/// tops y = -1, and y grows downwards as on the screen.
struct HeroScript {
    struct Sample {
        var at: CGPoint
        /// Across the stroke, to the brush's left: a unit vector.
        var across: CGVector
        /// How wide a band of its letter the brush uncovers here.
        var width: CGFloat
        /// The letter it is writing.
        var glyph: Int
        /// Ink left in the brush, 1...0.
        var load: CGFloat
        /// When the brush is here, in seconds from the first touch.
        var time: Double
        /// The first of a stroke: the brush has come down again.
        var starts: Bool
        /// How far along all that is written, in the same measure.
        var run: CGFloat
    }

    /// Ink that has gathered at the foot of a wet stroke and runs down the page.
    struct Drip {
        var from: CGPoint
        var length: CGFloat
        var width: CGFloat
        var alpha: CGFloat
        var starts: Double
        var takes: Double
    }

    /// A hair the brush has shed, or one that trailed where the brush left the paper.
    struct Hair {
        var from: CGPoint
        var bend: CGPoint
        var to: CGPoint
        var width: CGFloat
        var alpha: CGFloat
        var starts: Double
    }

    let samples: [Sample]
    /// How black the ink of an all but empty brush still is.
    private let palest: CGFloat
    let strays: [Hair]
    let drips: [Drip]
    /// How long the writing takes.
    let duration: Double
    /// All of it, drips and all.
    let bounds: CGRect
    /// The letters' outlines: the ink shows only inside the letter it is laid for.
    let outlines: [CGPath]
    /// What is written by the time each sample is: the box round the strokes up to it. It is
    /// what is kept in the middle of the screen.
    let written: [CGRect]

    /// The hairs of the brush, across its width.
    private static let hairs = 26
    /// Shades of ink the strokes are drawn in.
    fileprivate static let shades = 40
    private static let step: CGFloat = 0.02

    // MARK: The hand

    static let shared = HeroScript(HeroGlyphs.word)

    /// The part of the writing by which the page has been drawn back from to its proper size.
    static let drawnBack = 0.6
    /// How wide the strokes of the letters are, near enough, for what the page is centred on.
    private static let stroke: CGFloat = 0.26

    private init(_ word: HeroGlyphs.Word) {
        let takes = word.takes
        let palest = word.palest
        self.palest = palest
        outlines = HeroGlyphs.paths(word.outlines)
        var samples: [Sample] = []
        var run: CGFloat = 0
        // The path first: every pass as a smooth curve through its points, cut into even steps.
        let passes = word.passes
        let lines = passes.map { Self.even(Self.curve(through: $0.points.map { CGPoint(x: $0.0, y: $0.1) }), step: Self.step) }
        let total = lines.reduce(CGFloat(0)) { $0 + CGFloat(max(0, $1.count - 1)) * Self.step }
        // The brush moves at one pace, a little slower as it is set down.
        let pace = Double(total) / (takes - passes.reduce(0) { $0 + $1.lift })
        var time = 0.0
        var feet: [Int] = []
        for (n, line) in lines.enumerated() {
            let count = line.count
            guard count > 2 else { continue }
            time += passes[n].lift
            for i in 0..<count {
                let a = line[max(0, i - 2)], b = line[min(count - 1, i + 2)]
                let dx = b.x - a.x, dy = b.y - a.y
                let d = max(hypot(dx, dy), 1e-6)
                let tx = dx / d, ty = dy / d
                let along = CGFloat(i) * Self.step
                let spent = (run + along) / total
                samples.append(Sample(at: line[i], across: CGVector(dx: ty, dy: -tx), width: passes[n].width, glyph: passes[n].glyph,
                                      load: 1 - word.dries * pow(max(0, (spent - word.holds) / (1 - word.holds)), 1.25), time: time, starts: i == 0, run: run + along))
                var slow: CGFloat = passes[n].lift > 0 && along < 0.25 ? 1.4 : 1
                if word.rhythm {
                    // Set down slowly, then on its way; at the end either stopped, or flicked off.
                    func ease(_ x: CGFloat) -> CGFloat { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }
                    let left = CGFloat(count - 1 - i) * Self.step
                    slow = (1 + 1.3 * (1 - ease(along / 0.3))) / passes[n].speed
                    slow *= passes[n].flick ? 1 - 0.5 * (1 - ease(left / 0.5)) : 1 + 1.0 * (1 - ease(left / 0.22))
                }
                time += Double(Self.step) / pace * Double(slow)
            }
            run += CGFloat(count - 1) * Self.step
            feet.append(samples.count - 1)
        }
        // Stretched or squeezed to the time it is given.
        let last = samples.last?.time ?? 1
        for i in samples.indices { samples[i].time *= takes / last }
        self.samples = samples
        duration = takes

        // Ink runs from the feet of the H's two stems, where the wet brush stopped: not at
        // once, but when it has gathered, which is after the page has been drawn back from; and slowly.
        var drips: [Drip] = []
        func drip(pool: Int, aside: CGFloat, length: CGFloat, width: CGFloat, wait: Double, takes: Double) {
            guard pool < feet.count else { return }
            let s = samples[feet[pool]]
            drips.append(Drip(from: CGPoint(x: s.at.x + aside, y: s.at.y - 0.14), length: length, width: width,
                              alpha: Self.alpha(load: s.load, palest: palest), starts: word.takes * Self.drawnBack + 0.25 + wait, takes: takes))
        }
        for run in word.runs { drip(pool: run.pass, aside: run.aside, length: run.length, width: run.width, wait: run.wait, takes: run.takes) }
        self.drips = drips

        var hairs: [Hair] = []
        func random(_ n: Int, _ k: Int) -> CGFloat { Self.hash(n &* 131 &+ 7, k &* 17 &+ 3) }
        // Hairs that trail on where the brush leaves the paper: off the end of the H's bar,
        // and off the last of the o, where the brush is dry and splayed.
        for (n, foot) in feet.enumerated() where n == word.trails || n == feet.count - 1 {
            let s = samples[foot]
            let along = CGVector(dx: -s.across.dy, dy: s.across.dx)
            let dry = n == feet.count - 1
            for k in 0..<(dry ? word.frays.dry : word.frays.wet) {
                let aside = (random(n, k) - 0.5) * Self.stroke * 0.9
                let back = 0.06 + random(n, k + 40) * 0.18
                let length = ((dry ? 0.22 : 0.1) + random(n, k + 80) * (dry ? 0.5 : 0.22)) * word.frays.long
                let turn = (random(n, k + 120) - 0.5) * 0.5 * word.frays.long
                let from = CGPoint(x: s.at.x + s.across.dx * aside - along.dx * back, y: s.at.y + s.across.dy * aside - along.dy * back)
                let dir = CGVector(dx: along.dx * cos(turn) - along.dy * sin(turn), dy: along.dx * sin(turn) + along.dy * cos(turn))
                let to = CGPoint(x: from.x + dir.dx * (length + back), y: from.y + dir.dy * (length + back))
                let sag = (random(n, k + 160) - 0.5) * 0.12
                hairs.append(Hair(from: from, bend: CGPoint(x: (from.x + to.x) / 2 - dir.dy * sag, y: (from.y + to.y) / 2 + dir.dx * sag), to: to,
                                  width: 0.007 + random(n, k + 200) * 0.008, alpha: Self.alpha(load: s.load, palest: palest) * (0.75 + 0.25 * random(n, k + 240)), starts: s.time))
            }
        }
        // And hairs shed along the way, lying where they fell beside the strokes.
        for k in 0..<5 {
            let i = min(samples.count - 1, Int(CGFloat(samples.count) * (CGFloat(k) + 0.2 + 0.6 * random(900, k)) / 5))
            let s = samples[i]
            let side: CGFloat = random(901, k) < 0.5 ? -1 : 1
            let off = side * (Self.stroke * 0.75 + random(902, k) * 0.25)
            let angle = random(903, k) * 2 * .pi
            let length = 0.12 + random(904, k) * 0.2
            let mid = CGPoint(x: s.at.x + s.across.dx * off, y: s.at.y + s.across.dy * off)
            let dir = CGVector(dx: cos(angle), dy: sin(angle))
            let from = CGPoint(x: mid.x - dir.dx * length / 2, y: mid.y - dir.dy * length / 2)
            let to = CGPoint(x: mid.x + dir.dx * length / 2, y: mid.y + dir.dy * length / 2)
            let sag = (random(905, k) - 0.5) * 0.2 * length / 0.3
            hairs.append(Hair(from: from, bend: CGPoint(x: mid.x - dir.dy * sag, y: mid.y + dir.dx * sag), to: to,
                              width: 0.005 + random(906, k) * 0.004, alpha: 0.45 + 0.35 * random(907, k), starts: s.time))
        }
        self.strays = hairs

        var box = CGRect.null
        var written: [CGRect] = []
        written.reserveCapacity(samples.count)
        for s in samples {
            box = box.union(CGRect(x: s.at.x, y: s.at.y, width: 0, height: 0).insetBy(dx: -Self.stroke / 2, dy: -Self.stroke / 2))
            written.append(box)
        }
        self.written = written
        var all = outlines.reduce(CGRect.null) { $0.union($1.boundingBoxOfPath) }
        for d in drips { all = all.union(CGRect(x: d.from.x - d.width, y: d.from.y, width: d.width * 2, height: d.length + d.width)) }
        bounds = all
    }

    /// A smooth curve through the points (Catmull-Rom), as a fine polyline.
    private static func curve(through p: [CGPoint]) -> [CGPoint] {
        guard p.count > 1 else { return p }
        var out: [CGPoint] = []
        for i in 0..<(p.count - 1) {
            let p0 = p[max(0, i - 1)], p1 = p[i], p2 = p[i + 1], p3 = p[min(p.count - 1, i + 2)]
            for k in 0..<24 {
                let t = CGFloat(k) / 24, t2 = t * t, t3 = t2 * t
                func mix(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGFloat {
                    0.5 * (2 * b + (c - a) * t + (2 * a - 5 * b + 4 * c - d) * t2 + (3 * b - 3 * c + d - a) * t3)
                }
                out.append(CGPoint(x: mix(p0.x, p1.x, p2.x, p3.x), y: mix(p0.y, p1.y, p2.y, p3.y)))
            }
        }
        out.append(p[p.count - 1])
        return out
    }

    /// The same line cut into steps of one length.
    private static func even(_ line: [CGPoint], step: CGFloat) -> [CGPoint] {
        guard var last = line.first else { return [] }
        var out = [last]
        var owed = step
        for p in line.dropFirst() {
            var from = last
            var left = hypot(p.x - from.x, p.y - from.y)
            while left >= owed {
                let t = owed / left
                from = CGPoint(x: from.x + (p.x - from.x) * t, y: from.y + (p.y - from.y) * t)
                out.append(from)
                left -= owed
                owed = step
            }
            owed -= left
            last = p
        }
        return out
    }

    // MARK: The ink

    /// What has been drawn so far, kept from one frame to the next.
    final class Kept {
        fileprivate var reached = 0
        /// A path for every shade of ink, for every letter.
        fileprivate let paths = HeroGlyphs.word.outlines.map { _ in (0..<HeroScript.shades).map { _ in CGMutablePath() } }
    }

    /// How many samples the brush has passed by `time`.
    func reached(at time: Double) -> Int {
        var lo = 0, hi = samples.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if samples[mid].time <= time { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// How far each drip has run and by what way: it runs down the page as the page is held,
    /// so where it goes is not known until it has gone.
    final class Runs {
        fileprivate(set) var trails: [[CGPoint]] = []
        fileprivate(set) var spent: [CGFloat] = []
        fileprivate(set) var ways: [CGPoint] = []
        /// Where each leaves the stroke it has gathered at the edge of, which way it hung
        /// there, and how far it has gathered, 0…1.
        fileprivate(set) var edges: [CGPoint?] = []
        fileprivate(set) var hangs: [CGPoint] = []
        fileprivate(set) var swells: [CGFloat] = []
        /// All of them have run as far as they will.
        fileprivate(set) var finished = false
    }

    /// How long ink gathers at the edge of a stroke before it runs.
    static let gathers = 1.5

    /// Lets the drips run on for `step` seconds, to `time`. `down` is which way is down on
    /// the page, x to the right and y down it, as long as the pull that way is strong: 1 for a
    /// page held upright, next to nothing for one lying flat.
    func run(_ runs: Runs, to time: Double, by step: Double, down: CGPoint) {
        if runs.trails.isEmpty {
            runs.trails = drips.map { [$0.from] }
            runs.spent = drips.map { _ in 0 }
            runs.ways = drips.map { _ in CGPoint(x: 0, y: 1) }
            runs.edges = drips.map { _ in nil }
            runs.hangs = runs.ways
            runs.swells = drips.map { _ in 0 }
        }
        guard step > 0, time.isFinite else { return }
        let pull = hypot(down.x, down.y)
        var finished = true
        for (n, d) in drips.enumerated() where runs.spent[n] < d.length {
            finished = false
            guard time > d.starts - Self.gathers else { continue }
            // It turns toward the way down, not all at once; and on a page lying flat it
            // keeps the way it had, and only creeps.
            if pull > 0.08 {
                let k = CGFloat(min(1, step * 5))
                var way = runs.ways[n]
                way.x += (down.x / pull - way.x) * k
                way.y += (down.y / pull - way.y) * k
                let length = max(hypot(way.x, way.y), 0.001)
                runs.ways[n] = CGPoint(x: way.x / length, y: way.y / length)
            }
            if runs.edges[n] == nil {
                // Where the way down from where the ink lies comes out of the letter.
                let way = runs.ways[n]
                var at = d.from, out = 0
                while out < 120, outlines.contains(where: { $0.contains(at) }) {
                    at.x += way.x * 0.01
                    at.y += way.y * 0.01
                    out += 1
                }
                runs.edges[n] = at
                runs.hangs[n] = way
                runs.trails[n] = [at]
            }
            runs.swells[n] = CGFloat(min(1, max(0, (time - (d.starts - Self.gathers)) / Self.gathers)))
            guard time > d.starts else { continue }
            // Quick at first, then slower and slower as it thins.
            let left = max(0.0004, 1 - runs.spent[n] / d.length)
            let speed = 2 * d.length / CGFloat(d.takes) * left.squareRoot() * min(1.25, max(0.12, pull))
            let go = min(speed * CGFloat(step), d.length - runs.spent[n] + 0.0001)
            let way = runs.ways[n], head = runs.trails[n][runs.trails[n].count - 1]
            let to = CGPoint(x: head.x + way.x * go, y: head.y + way.y * go)
            runs.spent[n] += go
            // A new point of the way only when it has got somewhere; else the last one moves.
            let count = runs.trails[n].count
            if count > 1, hypot(head.x - runs.trails[n][count - 2].x, head.y - runs.trails[n][count - 2].y) < 0.012 {
                runs.trails[n][count - 1] = to
            } else {
                runs.trails[n].append(to)
            }
        }
        runs.finished = finished
    }

    /// When the last of the ink has stopped running.
    var settles: Double { drips.map { $0.starts + $0.takes }.max().map { max($0, duration) } ?? duration }

    /// How black the ink a brush this full leaves is.
    private static func alpha(load: CGFloat, palest: CGFloat) -> CGFloat {
        let t = min(1, max(0, (load - 0.12) / 0.6))
        return palest + (1 - palest) * t * t * (3 - 2 * t)
    }

    private static func hash(_ a: Int, _ b: Int) -> CGFloat {
        var h = UInt32(truncatingIfNeeded: a &* 374_761_393 &+ b &* 668_265_263)
        h = (h ^ (h >> 13)) &* 1_274_126_177
        return CGFloat((h ^ (h >> 16)) & 0xFFFF) / 65535
    }

    /// Whether a hair of the brush has ink to leave at a sample: all of them while the brush
    /// is full, fewer as it empties, in runs along the stroke, the outer hairs giving out first.
    private func marks(_ i: Int, hair j: Int) -> Bool {
        let s = samples[i]
        guard s.load < 0.52 else { return true }
        let along = s.run / 0.55
        let cell = Int(along.rounded(.down)), f = along - CGFloat(cell)
        let noise = Self.hash(cell, j) * (1 - f) + Self.hash(cell + 1, j) * f
        let fine = Self.hash(Int(s.run / 0.09), j &+ 97)
        let edge = abs(CGFloat(j) / CGFloat(Self.hairs - 1) - 0.5) * 2
        let dry = pow(1 - min(1, max(0, (s.load - 0.04) / 0.48)), 1.5)
        return noise * 0.82 + fine * 0.18 > dry * (0.78 + 0.18 * edge * edge)
    }

    /// The strokes as far as the brush has got by `time`, and the ink that has run from them,
    /// drawn in the script's own measure: scale and place the context first. `color` is the
    /// ink at its blackest. Thinner ink is drawn as a paler colour, not as a clearer one, for
    /// white paper: where a stroke crosses itself two layers of it do not add up to a darker
    /// patch, the darker of the two simply shows, as it would once dry.
    func draw(in cg: CGContext, at time: Double, color: (r: CGFloat, g: CGFloat, b: CGFloat), keeping kept: Kept, runs: Runs? = nil) {
        func ink(_ alpha: CGFloat) {
            cg.setFillColor(red: 1 + (color.r - 1) * alpha, green: 1 + (color.g - 1) * alpha, blue: 1 + (color.b - 1) * alpha, alpha: 1)
        }
        var reached = kept.reached
        while reached < samples.count, samples[reached].time <= time { reached += 1 }
        guard reached > 1 else { return }
        let hairs = Self.hairs
        let paths = kept.paths
        // Only what the brush has done since the last time is worked out; the rest is kept.
        for i in max(1, kept.reached)..<reached where !samples[i].starts {
            let a = samples[i - 1], b = samples[i]
            let shade = min(Self.shades - 1, Int(Self.alpha(load: b.load, palest: palest) * CGFloat(Self.shades)))
            let path = paths[b.glyph][shade]
            for j in 0..<hairs where marks(i, hair: j) {
                // A little wider than its share, so that wet hairs close up.
                let lo = (CGFloat(j) - 0.12) / CGFloat(hairs) - 0.5, hi = (CGFloat(j) + 1.12) / CGFloat(hairs) - 0.5
                path.move(to: CGPoint(x: a.at.x + a.across.dx * a.width * lo, y: a.at.y + a.across.dy * a.width * lo))
                path.addLine(to: CGPoint(x: a.at.x + a.across.dx * a.width * hi, y: a.at.y + a.across.dy * a.width * hi))
                path.addLine(to: CGPoint(x: b.at.x + b.across.dx * b.width * hi, y: b.at.y + b.across.dy * b.width * hi))
                path.addLine(to: CGPoint(x: b.at.x + b.across.dx * b.width * lo, y: b.at.y + b.across.dy * b.width * lo))
                path.closeSubpath()
            }
        }
        // Where the brush is set down it leaves a round head, and where it turns back on
        // itself, wet, a round elbow.
        for i in kept.reached..<reached {
            let s = samples[i]
            if !s.starts {
                guard s.load >= 0.3, i + 1 < samples.count, !samples[i + 1].starts else { continue }
                let n = samples[i + 1].across
                guard s.across.dx * n.dx + s.across.dy * n.dy < 0.985 else { continue }
            }
            let shade = min(Self.shades - 1, Int(Self.alpha(load: s.load, palest: palest) * CGFloat(Self.shades)))
            paths[s.glyph][shade].addEllipse(in: CGRect(x: s.at.x - s.width / 2, y: s.at.y - s.width / 2, width: s.width, height: s.width))
        }
        kept.reached = reached
        // The palest first, so that the darker lies over it.
        for (glyph, shades) in paths.enumerated() where glyph < outlines.count {
            cg.saveGState()
            cg.addPath(outlines[glyph])
            cg.clip()
            for (shade, path) in shades.enumerated() where !path.isEmpty {
                ink((CGFloat(shade) + 1) / CGFloat(Self.shades))
                cg.addPath(path)
                cg.fillPath()
            }
            cg.restoreGState()
        }
        cg.setLineCap(.round)
        for hair in strays where time > hair.starts {
            // Laid down along its length as the brush goes by.
            let t = CGFloat(min(1, (time - hair.starts) / 0.18))
            let bend = CGPoint(x: hair.from.x + (hair.bend.x - hair.from.x) * t, y: hair.from.y + (hair.bend.y - hair.from.y) * t)
            let over = CGPoint(x: hair.bend.x + (hair.to.x - hair.bend.x) * t, y: hair.bend.y + (hair.to.y - hair.bend.y) * t)
            let to = CGPoint(x: bend.x + (over.x - bend.x) * t, y: bend.y + (over.y - bend.y) * t)
            cg.setStrokeColor(red: 1 + (color.r - 1) * hair.alpha, green: 1 + (color.g - 1) * hair.alpha, blue: 1 + (color.b - 1) * hair.alpha, alpha: 1)
            cg.setLineWidth(hair.width)
            cg.move(to: hair.from)
            cg.addQuadCurve(to: to, control: bend)
            cg.strokePath()
        }
        if let runs {
            // Run where the page's tilt has taken them: a thread along the way each has come,
            // with a bead at its end.
            for (n, d) in drips.enumerated() {
                guard let edge = runs.edges[n] else { continue }
                let trail = runs.trails[n], head = trail[trail.count - 1], way = runs.ways[n], hang = runs.hangs[n]
                let w = d.width
                let shade = (r: 1 + (color.r - 1) * d.alpha, g: 1 + (color.g - 1) * d.alpha, b: 1 + (color.b - 1) * d.alpha)
                cg.setFillColor(red: shade.r, green: shade.g, blue: shade.b, alpha: 1)
                cg.setStrokeColor(red: shade.r, green: shade.g, blue: shade.b, alpha: 1)
                cg.setLineCap(.round)
                cg.setLineJoin(.round)
                // Out of the stroke to its edge.
                cg.setLineWidth(w * 1.7)
                cg.move(to: d.from)
                cg.addLine(to: edge)
                cg.strokePath()
                // It gathers at the edge first, a drop hanging there and growing; and when it
                // lets go, some of the drop stays behind.
                let g = runs.swells[n] * runs.swells[n] * (3 - 2 * runs.swells[n])
                let gone = min(1, runs.spent[n] / (w * 5))
                let pool = w * (0.45 + 1.15 * g) * (1 - 0.3 * gone)
                cg.saveGState()
                cg.translateBy(x: edge.x - hang.x * pool * 0.25, y: edge.y - hang.y * pool * 0.25)
                cg.rotate(by: atan2(hang.y, hang.x) - .pi / 2)
                cg.fillEllipse(in: CGRect(x: -pool, y: -pool * 0.95, width: pool * 2, height: pool * (2.05 + 0.25 * g)))
                cg.restoreGState()
                guard trail.count > 1 else { continue }
                // The way it has come: wide where it left the drop, and soon a thread.
                var along: CGFloat = 0
                for i in 1..<trail.count {
                    along += hypot(trail[i].x - trail[i - 1].x, trail[i].y - trail[i - 1].y)
                    cg.setLineWidth(w * (0.8 + 1.25 * exp(-along / (w * 2.2))))
                    cg.move(to: trail[i - 1])
                    cg.addLine(to: trail[i])
                    cg.strokePath()
                }
                // And the drop itself at the end of it, less of it the further it has run.
                let bead = w * (1.25 - 0.45 * min(1, runs.spent[n] / d.length)) * min(1, 0.6 + runs.spent[n] / (w * 3))
                cg.saveGState()
                cg.translateBy(x: head.x, y: head.y)
                cg.rotate(by: atan2(way.y, way.x) - .pi / 2)
                cg.fillEllipse(in: CGRect(x: -bead, y: -bead * 1.2, width: bead * 2, height: bead * 2.3))
                cg.restoreGState()
            }
            return
        }
        for d in drips where time > d.starts {
            let t = min(1, (time - d.starts) / d.takes)
            // Quick at first, then slower and slower as it thins.
            let length = d.length * CGFloat(1 - pow(1 - t, 2.0))
            guard length > 0.01 else { continue }
            let w = d.width
            let path = CGMutablePath()
            // A thread, a little narrower half way, with a bead at its end.
            path.move(to: CGPoint(x: d.from.x - w * 0.9, y: d.from.y))
            path.addQuadCurve(to: CGPoint(x: d.from.x - w * 0.42, y: d.from.y + length), control: CGPoint(x: d.from.x - w * 0.36, y: d.from.y + length * 0.3))
            path.addLine(to: CGPoint(x: d.from.x + w * 0.42, y: d.from.y + length))
            path.addQuadCurve(to: CGPoint(x: d.from.x + w * 0.9, y: d.from.y), control: CGPoint(x: d.from.x + w * 0.36, y: d.from.y + length * 0.3))
            path.closeSubpath()
            let bead = w * (0.62 + 0.22 * CGFloat(t))
            ink(d.alpha)
            cg.addPath(path)
            cg.fillPath()
            cg.fillEllipse(in: CGRect(x: d.from.x - bead, y: d.from.y + length - bead * 1.2, width: bead * 2, height: bead * 2.3))
        }
    }
}
