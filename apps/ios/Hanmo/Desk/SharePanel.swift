import SwiftUI
import UIKit

/// What goes into the shared picture, asked before the system share sheet comes up. The choices
/// are kept between launches.
struct SharePanel: View {
    let canvas: CanvasController
    let title: String
    let hasGuides: Bool
    /// A copybook shows on the sheet.
    var hasCopybook = false
    /// An effect (snow) is showing on the sheet.
    var hasEffects = false
    /// Called with the finished PNG file.
    let onReady: (URL) -> Void

    @AppStorage("shareHideGuides") private var hideGuides = false
    @AppStorage("shareHidePaper") private var hidePaper = false
    @AppStorage("shareHideCopybook") private var hideCopybook = false
    @AppStorage("shareHideEffects") private var hideEffects = false
    @State private var preview: UIImage?
    @State private var working = false
    @State private var failed = false

    private var guides: Bool { hasGuides && !hideGuides }
    /// The copybook lies on the paper, and goes with it.
    private var copybook: Bool { hasCopybook && !hideCopybook && !hidePaper }
    private var effects: Bool { hasEffects && !hideEffects }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ZStack {
                if let preview {
                    Image(uiImage: preview)
                        .resizable()
                        .scaledToFit()
                        .background { if hidePaper { Checkerboard() } }
                        .clipShape(RoundedRectangle(cornerRadius: hidePaper ? 6 : 3))
                        .shadow(color: .black.opacity(hidePaper ? 0 : 0.16), radius: 4, y: 2)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 190)

            VStack(spacing: 0) {
                Toggle("隐藏网格线", isOn: $hideGuides)
                    .disabled(!hasGuides)
                    .padding(.vertical, 9)
                Divider()
                Toggle("隐藏背景（透明 PNG）", isOn: $hidePaper)
                    .padding(.vertical, 9)
                if hasCopybook {
                    Divider()
                    Toggle("隐藏字帖", isOn: hidePaper ? .constant(true) : $hideCopybook)
                        .disabled(hidePaper)
                        .padding(.vertical, 9)
                }
                if hasEffects {
                    Divider()
                    Toggle("隐藏特效", isOn: $hideEffects)
                        .padding(.vertical, 9)
                }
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
                    Text(working ? "正在生成图片…" : "分享")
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
        .onAppear(perform: refresh)
        .onChanged(of: hideGuides) { _ in refresh() }
        .onChanged(of: hidePaper) { _ in refresh() }
        .onChanged(of: hideCopybook) { _ in refresh() }
        .onChanged(of: hideEffects) { _ in refresh() }
    }

    private func refresh() {
        preview = canvas.picture(guides: guides, paper: !hidePaper, copybook: copybook, effects: effects, maxSide: 760)
    }

    private func share() {
        failed = false
        working = true
        let guides = guides, paper = !hidePaper, copybook = copybook, effects = effects, title = title
        Task {
            // Let the button show that it is working before the sheet is drawn.
            try? await Task.sleep(for: .milliseconds(30))
            guard canvas.canUseGPU else {
                working = false
                failed = true
                return
            }
            // Drawing the sheet is quick; packing it into a PNG is the slow part and is kept
            // off the main thread.
            let image = canvas.picture(guides: guides, paper: paper, copybook: copybook, effects: effects)
            let url = await Task.detached(priority: .userInitiated) { () -> URL? in
                guard let data = image?.pngData() else { return nil }
                let cleaned = title
                    .replacingOccurrences(of: "/", with: "-")
                    .replacingOccurrences(of: ":", with: "-")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let stem = String((cleaned.isEmpty ? "翰墨" : cleaned).prefix(80))
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("export", isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let url = dir.appendingPathComponent(stem + ".png")
                do {
                    try data.write(to: url, options: .atomic)
                    return url
                } catch {
                    return nil
                }
            }.value
            working = false
            if let url {
                onReady(url)
            } else {
                failed = true
                ReviewPrompt.trouble()
            }
        }
    }
}

/// The grey squares that stand for "nothing here".
private struct Checkerboard: View {
    var body: some View {
        Canvas { context, size in
            let side: CGFloat = 10
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.97)))
            for row in 0...Int(size.height / side) {
                for col in 0...Int(size.width / side) where (row + col) % 2 == 1 {
                    context.fill(Path(CGRect(x: CGFloat(col) * side, y: CGFloat(row) * side, width: side, height: side)),
                                 with: .color(Color(white: 0.84)))
                }
            }
        }
    }
}

/// Sits behind the share button so the system share sheet has a view to point at.
struct ShareAnchor: UIViewRepresentable {
    @MainActor
    final class Box {
        /// Every view made for this anchor. SwiftUI may build more than one, and a view put
        /// behind a bar button is not always the one on screen: on iPadOS 27 it never reaches a
        /// window at all.
        private let views = NSHashTable<UIView>.weakObjects()

        /// Where the panel that asked for the share was pointing, taken while it goes away.
        private var source: (item: UIPopoverPresentationControllerSourceItem?, view: UIView?, rect: CGRect)?

        fileprivate func add(_ view: UIView) { views.add(view) }

        /// The anchor's view that is in a window now.
        private var shownView: UIView? {
            views.allObjects.first { $0.window != nil && !$0.isHidden }
        }

        /// Brings up the system share sheet for `url`, once whatever is on top has gone away.
        func present(_ url: URL, attempt: Int = 0) { present([url], attempt: attempt) }

        /// The share sheet for several files at once.
        func present(_ urls: [URL], attempt: Int = 0) {
            if attempt == 0 { source = nil }
            let view = shownView
            guard let window = view?.window ?? Self.keyWindow else { return }
            // The controller the button belongs to, so that inside a full-screen cover the sheet
            // goes over the cover, not the screen under it.
            var responder: UIResponder? = view
            while let r = responder, !(r is UIViewController) { responder = r.next }
            guard let base = (responder as? UIViewController) ?? window.rootViewController else { return }

            var top = base
            while let next = top.presentedViewController { top = next }
            if top !== base, top.isBeingDismissed {
                // The panel the button opened is still going away. It knows where the button
                // is, which the anchor may not.
                if source == nil, let popover = top.presentationController as? UIPopoverPresentationController {
                    source = (popover.sourceItem, popover.sourceView, popover.sourceRect)
                }
                if attempt < 30 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { self.present(urls, attempt: attempt + 1) }
                    return
                }
            }

            let sheet = UIActivityViewController(activityItems: urls, applicationActivities: nil)
            // Saved, sent or copied, not just closed: one of the good moments a rating is asked after.
            sheet.completionWithItemsHandler = { _, completed, _, _ in
                if completed { Task { @MainActor in ReviewPrompt.shared() } }
            }
            if let popover = sheet.popoverPresentationController {
                if let view {
                    popover.sourceView = view
                    popover.sourceRect = view.bounds
                } else if let source, source.item != nil || source.view?.window != nil {
                    if let item = source.item {
                        popover.sourceItem = item
                    } else {
                        popover.sourceView = source.view
                        popover.sourceRect = source.rect
                    }
                } else {
                    // Nothing to point at: the top corner, where the bar keeps the button.
                    popover.sourceView = window
                    popover.sourceRect = CGRect(x: window.bounds.maxX - 60, y: window.safeAreaInsets.top, width: 1, height: 1)
                }
            }
            top.present(sheet, animated: true)
        }

        private static var keyWindow: UIWindow? {
            UIApplication.shared.connectedScenes
                .compactMap { ($0 as? UIWindowScene)?.keyWindow }
                .first
        }
    }

    let anchor: Box

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        anchor.add(view)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { anchor.add(view) }
}
