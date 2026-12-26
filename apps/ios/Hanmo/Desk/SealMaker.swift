import CoreText
import SwiftUI
import UIKit

/// 制印: having a seal of one's own cut. The letters are typed, set in seal script and fitted
/// to the stone as they are typed; what the seal would print shows above.
struct SealMakerView: View {
    /// A seal has been cut and put on the shelf.
    let onDone: (Seal) -> Void

    @EnvironmentObject private var pro: ProStore
    @Environment(\.dismiss) private var dismiss
    @State private var typed = ""
    @State private var white = false
    @State private var tall = false
    @State private var script = SealScript.small
    /// The fonts fetched so far.
    @State private var fonts: [SealScript: SealFontBox] = [:]
    /// How far each font being fetched has come.
    @State private var fetched: [SealScript: Double] = [:]
    @State private var fetchFailed: String?
    @State private var fetchRound = 0
    /// Turn short forms to full ones, where the script has only the full.
    @State private var turning = true
    /// The face last cut, with what it was cut from.
    @State private var carved: Carved?
    @State private var paywall = false
    @State private var failed = false
    @FocusState private var typing: Bool

    private var font: SealFontBox? { fonts[script] }
    private var letters: [Character] { SealCarver.letters(typed, in: script, turning: turning) }
    private var missing: [Character] { font.map { SealCarver.missing(letters, in: $0.font) } ?? [] }
    private var order: Order {
        Order(letters: String(letters), white: white, tall: tall, script: script, hasFont: font != nil)
    }
    /// Only a face cut from what the sheet shows now may be kept: while it is being cut again
    /// the one on show is of what was there before.
    private var ready: Bool { carved?.order == order && !letters.isEmpty && missing.isEmpty }
    private var picture: UIImage? { carved?.picture }

    /// What the face is cut from: when any of it changes the face is cut again.
    private struct Order: Equatable {
        var letters: String
        var white: Bool
        var tall: Bool
        var script: SealScript
        var hasFont: Bool
    }

    private struct Carved {
        let order: Order
        let cut: SealCarver.Cut
        let picture: UIImage?
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    preview
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("印文，一到四个字", text: $typed)
                            .focused($typing)
                            .font(.system(size: 17))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .submitLabel(.done)
                            .padding(.horizontal, 14)
                            .frame(height: 46)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        note
                    }
                    Picker("字体", selection: $script) {
                        ForEach(SealScript.allCases) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if script.fullFormsOnly {
                        Toggle("简体转成繁体", isOn: $turning)
                            .font(.system(size: 15))
                            .padding(.horizontal, 4)
                    }
                    Picker("印文", selection: $white) {
                        Text("朱文").tag(false)
                        Text("白文").tag(true)
                    }
                    .pickerStyle(.segmented)
                    Picker("印形", selection: $tall) {
                        Text("方印").tag(false)
                        Text("长印").tag(true)
                    }
                    .pickerStyle(.segmented)
                }
                .padding(20)
                .frame(maxWidth: 440)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("制印")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("刻成") { finish() }
                        .fontWeight(.semibold)
                        .disabled(!ready)
                }
            }
            .sheet(isPresented: $paywall) { PaywallView(reason: .seal) }
            .alert("这方印没有刻成，再试一次。", isPresented: $failed) {}
        }
        .task(id: [script.rawValue, String(fetchRound)]) { await fetch() }
        .task(id: order) { await carve() }
        .onChange(of: script) { _, _ in fetchFailed = nil }
        .onChange(of: typed) { _, now in
            // No more than a face takes; what is being composed is left alone until it is set.
            let kept = now.filter { !$0.isWhitespace && !$0.isNewline }
            if kept.count > 12 { typed = String(kept.prefix(12)) }
        }
        .onAppear { typing = true }
    }

    /// What the seal would print, on paper.
    private var preview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(red: 0.96, green: 0.94, blue: 0.89))
            if font == nil {
                fetching
            } else if let picture, !letters.isEmpty {
                Color(red: 0.73, green: 0.16, blue: 0.11)
                    .aspectRatio(picture.size.width / max(picture.size.height, 1), contentMode: .fit)
                    .mask { Image(uiImage: picture).resizable().interpolation(.high).luminanceToAlpha() }
                    .padding(26)
                    .transition(.opacity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: String(letters)))
            } else {
                Text("印文会刻在这里")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.black.opacity(0.35))
            }
        }
        .frame(height: 230)
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.1))
        }
    }

    /// The script is on its way, or did not come.
    @ViewBuilder
    private var fetching: some View {
        if let fetchFailed {
            VStack(spacing: 10) {
                Text("这种字体没有取到")
                    .font(.system(size: 14, weight: .medium))
                Text(verbatim: fetchFailed)
                    .font(.system(size: 12))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                Button("再试一次") {
                    self.fetchFailed = nil
                    fetchRound += 1
                }
                .buttonStyle(.bordered)
            }
            .foregroundStyle(Color.black.opacity(0.6))
            .padding(.horizontal, 24)
        } else {
            VStack(spacing: 10) {
                ProgressView(value: fetched[script] ?? 0)
                    .frame(width: 140)
                Text("正在取字体…")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.black.opacity(0.5))
            }
        }
    }

    /// What the hand should know about the letters as they stand.
    @ViewBuilder
    private var note: some View {
        Group {
            if !missing.isEmpty {
                Text("这种字体里没有「\(String(missing))」，换个字或换种字体")
                    .foregroundStyle(Color(red: 0.73, green: 0.16, blue: 0.11))
            } else if SealCarver.plain(typed).count > SealCarver.most {
                Text("一方印最多刻 \(SealCarver.most) 个字，多出来的不刻")
                    .foregroundStyle(.secondary)
            } else if !letters.isEmpty, String(letters) != SealCarver.plain(typed) {
                Text("篆书只有繁体，刻的是「\(String(letters))」；要照原字刻，关掉下面的开关")
                    .foregroundStyle(.secondary)
            } else {
                Text("从右往左、从上往下读。朱文印出红字，白文印出红底白字")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12))
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 4)
    }

    private func fetch() async {
        let script = script
        guard fonts[script] == nil else { return }
        do {
            let got = try await script.source.font { share in
                Task { @MainActor in fetched[script] = share }
            }
            fonts[script] = got
        } catch {
            // Only if it is still the one being asked for: not one left behind for another,
            // nor one a second try has taken over from.
            if !Task.isCancelled, script == self.script { fetchFailed = error.localizedDescription }
        }
    }

    private func carve() async {
        guard let font, !letters.isEmpty, missing.isEmpty else {
            carved = nil
            return
        }
        let order = order, letters = letters, white = white, tall = tall, stretch = script.stretch
        // The hand is still typing: wait for it to stop.
        try? await Task.sleep(nanoseconds: 120_000_000)
        guard !Task.isCancelled else { return }
        let made = await Task.detached(priority: .userInitiated) {
            SealCarver.carve(letters, white: white, tall: tall, font: font.font, stretch: stretch)
        }.value
        guard !Task.isCancelled else { return }
        let now = made.map { Carved(order: order, cut: $0, picture: $0.image) }
        withAnimation(.easeOut(duration: 0.15)) { carved = now }
    }

    private func finish() {
        guard pro.isPro else {
            typing = false
            paywall = true
            return
        }
        // The letters, the kind and the face all from the one cutting, and that of what shows now.
        guard let carved, carved.order == order,
              let seal = SealShelf.shared.add(text: carved.order.letters, white: carved.order.white, cut: carved.cut) else {
            failed = true
            return
        }
        onDone(seal)
        dismiss()
    }
}
