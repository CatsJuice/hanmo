import SwiftUI

/// 书写回放：在一张白纸上，按原来的笔顺和节奏把字重新写一遍。
struct PlaybackView: View {
    let artwork: Artwork
    let recording: InkRecording
    let onClose: () -> Void

    @CurrentDesk private var desk
    @EnvironmentObject private var pro: ProStore
    @StateObject private var canvas = CanvasController()
    /// A brush of its own, so playing back leaves the one on the desk as it was.
    @State private var brush = BrushState()
    @State private var speed: Double = 1
    @State private var exporting = false
    @State private var paywall = false
    @State private var shareAnchor = ShareAnchor.Box()

    private static let speeds: [Double] = [1, 2, 4, 8]

    var body: some View {
        ZStack {
            WoodSurface()
            PaperCanvas(controller: canvas, brush: brush)
        }
        .ignoresSafeArea()
        .overlay(alignment: .top) { header }
        .overlay(alignment: .bottom) { controls }
        .task { start() }
        .sheet(isPresented: $paywall) { PaywallView(reason: .export) }
        .persistentSystemOverlays(.hidden)
        .statusBarHidden()
    }

    private var header: some View {
        HStack(spacing: 12) {
            DeskButton(symbol: "xmark", label: "关闭回放", action: onClose)
            Text(artwork.title)
                .font(.system(size: 18, weight: .semibold, design: .serif))
                .foregroundStyle(desk.textColor)
                .shadow(color: desk.textShadow, radius: 1, y: 1)
                .lineLimit(1)
            Spacer(minLength: 12)
            if canvas.isZoomed {
                DeskButton(symbol: "arrow.down.right.and.arrow.up.left", label: "还原缩放") { canvas.resetZoom() }
            }
            DeskButton(symbol: "square.and.arrow.up", label: "导出视频") {
                canvas.pause()
                // Watching is free; taking the video away is Pro.
                if pro.isPro { exporting = true } else { paywall = true }
            }
            .background(ShareAnchor(anchor: shareAnchor))
            .popover(isPresented: $exporting) {
                VideoExportPanel(artwork: artwork, recording: recording, speed: speed) { url in
                    exporting = false
                    shareAnchor.present(url)
                }
                .panelBackground()
            }
        }
        .padding(12)
    }

    private var controls: some View {
        HStack(spacing: Device.isPhone ? 8 : 14) {
            Button {
                canvas.restart()
            } label: {
                Image(systemName: "backward.end.fill").frame(width: 36, height: 36)
            }
            .accessibilityLabel("从头播放")

            Button {
                if canvas.isPlaying { canvas.pause() } else { canvas.resume() }
            } label: {
                Image(systemName: canvas.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 20))
                    .frame(width: 40, height: 40)
            }
            .accessibilityLabel(canvas.isPlaying ? "暂停" : "播放")

            ProgressView(value: min(canvas.playhead, canvas.playLength), total: max(canvas.playLength, 0.01))
                .tint(.primary)
                // On an iPhone the bar takes what the buttons leave.
                .frame(minWidth: 60, maxWidth: 260)

            Text("\(Self.clock(canvas.playhead)) / \(Self.clock(canvas.playLength))")
                .font(.system(size: 13).monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize()

            Menu {
                Picker("速度", selection: $speed) {
                    ForEach(Self.speeds, id: \.self) { Text("\(Int($0))×").tag($0) }
                }
            } label: {
                Text("\(Int(speed))×")
                    .font(.system(size: 15, weight: .semibold).monospacedDigit())
                    .frame(minWidth: 36, minHeight: 36)
            }
            .accessibilityLabel("播放速度")
        }
        .font(.system(size: 17, weight: .semibold))
        .foregroundStyle(.primary)
        .buttonStyle(.plain)
        .padding(.horizontal, Device.isPhone ? 12 : 18)
        .padding(.vertical, 8)
        .deskGlass(in: Capsule(), interactive: false)
        .environment(\.colorScheme, desk.isLight ? .light : .dark)
        .padding(.horizontal, 12)
        .padding(.bottom, Device.isPhone ? 8 : 24)
        .onChanged(of: speed) { canvas.setSpeed($0) }
    }

    private func start() {
        canvas.setPaper(artwork.paper)
        canvas.setGuide(artwork.guide)
        canvas.layOut(widthCM: artwork.widthCM, heightCM: artwork.heightCM, ink: nil)
        canvas.setDecor(artwork.printedDecor, widthCM: artwork.widthCM, heightCM: artwork.heightCM,
                        diamond: artwork.couplet?.spec.single == true)
        canvas.setSpeed(speed)
        canvas.play(recording)
    }

    private static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Picks the speed and size of the video, renders it, and hands the file on.
struct VideoExportPanel: View {
    let artwork: Artwork
    let recording: InkRecording
    let onReady: (URL) -> Void

    @State private var speed: Double
    @AppStorage("videoQuality") private var quality = PlaybackVideo.Quality.hd
    @State private var progress: Double?
    @State private var job: PlaybackVideo?
    @State private var failed = false

    init(artwork: Artwork, recording: InkRecording, speed: Double, onReady: @escaping (URL) -> Void) {
        self.artwork = artwork
        self.recording = recording
        self.onReady = onReady
        _speed = State(initialValue: speed)
    }

    private var length: Double { InkPlayer(recording: recording).duration / speed + 2 }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("导出书写视频")
                .font(.system(size: 17, weight: .semibold))

            VStack(alignment: .leading, spacing: 8) {
                Text("速度").font(.system(size: 13)).foregroundStyle(.secondary)
                Picker("速度", selection: $speed) {
                    ForEach([1.0, 2, 4, 8], id: \.self) { Text("\(Int($0))×").tag($0) }
                }
                .pickerStyle(.segmented)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("清晰度").font(.system(size: 13)).foregroundStyle(.secondary)
                Picker("清晰度", selection: $quality) {
                    ForEach(PlaybackVideo.Quality.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            .disabled(progress != nil)

            Text("约 \(Self.clock(length))，MP4")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)

            if failed {
                Text("视频生成失败，请再试一次。")
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
            }

            if let progress {
                VStack(spacing: 10) {
                    ProgressView(value: progress)
                    Button("取消", role: .cancel) { job?.cancel() }
                        .font(.system(size: 15))
                }
            } else {
                Button(action: start) {
                    Text("导出")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(Capsule().fill(Color.primary.opacity(0.88)))
                        .foregroundStyle(Color(.systemBackground))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(20)
        .frame(width: 340)
        .interactiveDismissDisabled(progress != nil)
        .onDisappear { job?.cancel() }
    }

    private func start() {
        guard GPULifecycle.isAllowed else { return }
        failed = false
        progress = 0
        let video = PlaybackVideo(recording: recording, artwork: artwork, speed: speed, quality: quality)
        job = video
        let cleaned = artwork.title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = " " + String(localized: "书写") + ".mp4"
        let maxBase = max(1, 80 - suffix.count)
        let stem = String((cleaned.isEmpty ? "翰墨" : cleaned).prefix(maxBase))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("export", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(stem + suffix)
        Task {
            let result: Bool? = await Task.detached(priority: .userInitiated) {
                try? video.render(to: url) { value in
                    Task { @MainActor in if progress != nil { progress = value } }
                }
            }.value
            job = nil
            progress = nil
            switch result {
            case true?: onReady(url)
            case false?: break
            case nil:
                failed = true
                ReviewPrompt.trouble()
            }
        }
    }

    private static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        return s < 60 ? String(localized: "\(s) 秒") : String(localized: "\(s / 60) 分 \(String(format: "%02d", s % 60)) 秒")
    }
}
