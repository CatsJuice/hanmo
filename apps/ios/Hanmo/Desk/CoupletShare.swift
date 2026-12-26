import Metal
import SwiftUI

/// Pictures of a couplet's sheets: the one on the desk from the canvas, the others drawn from
/// their saved ink.
@MainActor
enum CoupletPictures {
    /// A sheet that is not on the desk, at full resolution (or `maxSide`).
    static func picture(_ work: Artwork, store: ArtworkStore, guides: Bool, paper: Bool, maxSide: Int) -> UIImage? {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        guard let renderer = PaperRenderer(device: device) else { return nil }
        let size = simulationSize(widthCM: work.widthCM, heightCM: work.heightCM)
        let screenPxPerCM = 132.0 * Double(UIScreen.main.nativeScale) / 2.54
        renderer.paper = work.paper
        renderer.resize(width: size.width, height: size.height, detail: Float(screenPxPerCM / size.pxPerCM))
        renderer.pxPerCM = Float(size.pxPerCM)
        renderer.guide = work.guide
        let diamond = work.couplet?.spec.single == true
        renderer.diamond = diamond
        if let decor = work.printedDecor {
            renderer.setDecorImage(DecorPainter.image(decor, widthCM: work.widthCM, heightCM: work.heightCM,
                                                      layout: work.guide.layout(widthCM: work.widthCM, heightCM: work.heightCM),
                                                      longSide: min(6144, max(renderer.fineWidth, renderer.fineHeight)),
                                                      diamond: diamond))
        }
        // Ink written at another size cannot be laid on this one: the sheet goes out blank.
        if work.inkWidth == size.width, work.inkHeight == size.height, let ink = store.loadInk(for: work) {
            renderer.loadInk(ink)
            if let fine = store.loadFine(for: work) { renderer.loadFine(fine) }
        }
        return renderer.image(maxSide: maxSide, guides: guides, bare: !paper, copybook: false)
    }

    /// The sheets hung as they will be on the door, `maxSide` pixels along the longer side.
    static func hanging(_ pictures: [CoupletRole: UIImage], spec: CoupletSpec, sizes: [CoupletRole: CGSize],
                        paper: Bool, maxSide: CGFloat) -> UIImage? {
        let line = sizes[.upper] ?? sizes[.lower] ?? CGSize(width: spec.sheet(.upper).widthCM, height: spec.sheet(.upper).heightCM)
        let banner = sizes[.banner] ?? CGSize(width: spec.sheet(.banner).widthCM, height: spec.sheet(.banner).heightCM)
        let hanging = CoupletHanging(banner: banner, line: line, rightToLeft: spec.rightToLeft)
        let places = hanging.places.filter { pictures[$0.role] != nil }
        guard !places.isEmpty else { return nil }
        // Only what is chosen is drawn, with a margin round it.
        let used = places.map(\.rect).reduce(places[0].rect) { $0.union($1) }
        let margin = hanging.size.width * 0.03
        let box = used.insetBy(dx: -margin, dy: -margin)
        let k = maxSide / max(box.width, box.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = paper
        return UIGraphicsImageRenderer(size: CGSize(width: (box.width * k).rounded(), height: (box.height * k).rounded()), format: format).image { ctx in
            if paper {
                UIColor(white: 0.95, alpha: 1).setFill()
                ctx.fill(CGRect(origin: .zero, size: ctx.format.bounds.size))
            }
            for place in places {
                let r = place.rect.offsetBy(dx: -box.minX, dy: -box.minY)
                pictures[place.role]?.draw(in: CGRect(x: r.minX * k, y: r.minY * k, width: r.width * k, height: r.height * k))
            }
        }
    }
}

/// 分享 for a couplet: which sheets, and whether each goes as its own picture or all hung
/// together in one.
struct CoupletSharePanel: View {
    @EnvironmentObject private var store: ArtworkStore
    let canvas: CanvasController
    /// The sheet on the desk.
    let current: Artwork
    let onReady: ([URL]) -> Void

    @AppStorage("shareHideGuides") private var hideGuides = false
    @AppStorage("shareHidePaper") private var hidePaper = false
    @AppStorage("coupletShareTogether") private var together = true
    @State private var chosen: Set<CoupletRole> = Set(CoupletRole.allCases)
    @State private var working = false
    @State private var failed = false

    private var spec: CoupletSpec { current.couplet?.spec ?? CoupletSpec() }
    private var sheets: [Artwork] { store.members(of: current) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker("导出方式", selection: $together) {
                Text("拼成一张").tag(true)
                Text("分张导出").tag(false)
            }
            .pickerStyle(.segmented)

            HStack(spacing: 8) {
                ForEach([CoupletRole.banner, .upper, .lower], id: \.self) { role in
                    let on = chosen.contains(role)
                    Button {
                        if on { if chosen.count > 1 { chosen.remove(role) } } else { chosen.insert(role) }
                    } label: {
                        Label(role.localizedName, systemImage: on ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 14, weight: on ? .semibold : .regular))
                            .frame(maxWidth: .infinity, minHeight: 38)
                            .background(Color.primary.opacity(on ? 0.1 : 0.04), in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }

            VStack(spacing: 0) {
                Toggle("隐藏网格线", isOn: $hideGuides)
                    .padding(.vertical, 9)
                Divider()
                Toggle("隐藏背景（透明 PNG）", isOn: $hidePaper)
                    .padding(.vertical, 9)
            }
            .font(.system(size: 15))
            .padding(.horizontal, 14)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))

            if failed {
                Text("图片生成失败，请再试一次。")
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
            }

            Button(action: share) {
                HStack(spacing: 8) {
                    if working { ProgressView().tint(Color(.systemBackground)) }
                    Text(working ? "正在生成图片…" : together || chosen.count == 1 ? "分享" : "分享 \(chosen.count) 张")
                        .font(.system(size: 16, weight: .semibold))
                }
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(Capsule().fill(Color.primary.opacity(working ? 0.5 : 0.88)))
                .foregroundStyle(Color(.systemBackground))
            }
            .buttonStyle(.plain)
            .disabled(working)
        }
        .padding(20)
        .frame(width: 340)
    }

    /// Builds a safe, bounded `.png` filename while keeping an optional role suffix distinct even
    /// when `title` exceeds 80 characters.
    static func exportFilename(title: String, roleSuffix: String? = nil) -> String {
        let cleaned = title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = cleaned.isEmpty ? "翰墨" : cleaned
        let tail = roleSuffix.map { " \($0).png" } ?? ".png"
        let maxBase = max(1, 80 - tail.count)
        return String(base.prefix(maxBase)) + tail
    }

    private func share() {
        failed = false
        working = true
        let guides = !hideGuides, paper = !hidePaper, together = together, title = current.title
        let roles = [CoupletRole.banner, .upper, .lower].filter(chosen.contains)
        Task {
            try? await Task.sleep(for: .milliseconds(30))
            guard canvas.canUseGPU else {
                working = false
                failed = true
                return
            }
            var pictures: [CoupletRole: UIImage] = [:]
            var sizes: [CoupletRole: CGSize] = [:]
            let sheetSide = together ? 3600 : 6000
            for sheet in sheets {
                guard canvas.canUseGPU else {
                    working = false
                    failed = true
                    return
                }
                guard let role = sheet.couplet?.role else { continue }
                sizes[role] = CGSize(width: sheet.widthCM, height: sheet.heightCM)
                guard roles.contains(role) else { continue }
                pictures[role] = autoreleasepool {
                    sheet.id == current.id
                        ? canvas.picture(guides: guides, paper: paper, copybook: false, maxSide: sheetSide)
                        : CoupletPictures.picture(sheet, store: store, guides: guides, paper: paper, maxSide: sheetSide)
                }
                await Task.yield()
            }
            var files: [(filename: String, image: UIImage)] = []
            if together {
                if let image = CoupletPictures.hanging(pictures, spec: spec, sizes: sizes, paper: paper, maxSide: 6000) {
                    files.append((Self.exportFilename(title: title), image))
                }
            } else {
                for role in roles {
                    if let image = pictures[role] {
                        files.append((Self.exportFilename(title: title, roleSuffix: role.localizedName), image))
                    }
                }
            }
            pictures.removeAll()
            let urls = await Task.detached(priority: .userInitiated) { () -> [URL] in
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("export", isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                return files.compactMap { filename, image in
                    let url = dir.appendingPathComponent(filename)
                    guard let data = autoreleasepool(invoking: { image.pngData() }),
                          (try? data.write(to: url, options: .atomic)) != nil else { return nil }
                    return url
                }
            }.value
            working = false
            if urls.isEmpty || urls.count < files.count || files.isEmpty {
                failed = true
                ReviewPrompt.trouble()
            } else {
                onReady(urls)
            }
        }
    }
}
