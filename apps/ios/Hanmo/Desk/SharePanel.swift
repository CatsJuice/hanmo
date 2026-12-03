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
    /// Called with the finished PNG file.
    let onReady: (URL) -> Void

    @AppStorage("shareHideGuides") private var hideGuides = false
    @AppStorage("shareHidePaper") private var hidePaper = false
    @AppStorage("shareHideCopybook") private var hideCopybook = false
    @State private var preview: UIImage?
    @State private var working = false
    @State private var failed = false

    private var guides: Bool { hasGuides && !hideGuides }
    /// The copybook lies on the paper, and goes with it.
    private var copybook: Bool { hasCopybook && !hideCopybook && !hidePaper }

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
    }

    private func refresh() {
        preview = canvas.picture(guides: guides, paper: !hidePaper, copybook: copybook, maxSide: 760)
    }

    private func share() {
        failed = false
        working = true
        let guides = guides, paper = !hidePaper, copybook = copybook, title = title
        Task {
            // Let the button show that it is working before the sheet is drawn.
            try? await Task.sleep(for: .milliseconds(30))
            // Drawing the sheet is quick; packing it into a PNG is the slow part and is kept
            // off the main thread.
            let image = canvas.picture(guides: guides, paper: paper, copybook: copybook)
            let url = await Task.detached(priority: .userInitiated) { () -> URL? in
                guard let data = image?.pngData() else { return nil }
                let name = title.replacingOccurrences(of: "/", with: "-")
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("export", isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let url = dir.appendingPathComponent((name.isEmpty ? "翰墨" : name) + ".png")
                do {
                    try data.write(to: url, options: .atomic)
                    return url
                } catch {
                    return nil
                }
            }.value
            working = false
            if let url { onReady(url) } else { failed = true }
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
        fileprivate weak var view: UIView?

        /// Brings up the system share sheet for `url`, once whatever is on top has gone away.
        func present(_ url: URL, attempt: Int = 0) {
            guard let view, view.window != nil else { return }
            // The controller the button belongs to, so that inside a full-screen cover the sheet
            // goes over the cover, not the screen under it.
            var responder: UIResponder? = view
            while let r = responder, !(r is UIViewController) { responder = r.next }
            guard let root = (responder as? UIViewController) ?? view.window?.rootViewController else { return }
            if root.presentedViewController != nil, attempt < 30 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { self.present(url, attempt: attempt + 1) }
                return
            }
            let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            sheet.popoverPresentationController?.sourceView = view
            sheet.popoverPresentationController?.sourceRect = view.bounds
            root.present(sheet, animated: true)
        }
    }

    let anchor: Box

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        anchor.view = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { anchor.view = view }
}
