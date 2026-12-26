import SwiftUI

/// 设置：Pro、作品额度、iCloud 同步。
///
/// Laid out as a stack of soft cards: one inked card for Pro, then a card per subject, each
/// row led by a tile. Ink only, on the desk the gallery lies on.
struct SettingsView: View {
    @EnvironmentObject private var store: ArtworkStore
    @EnvironmentObject private var pro: ProStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var paywall: PaywallReason?

    @CurrentDesk private var desk

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.bottom, 20)

                proCard
                if let problem = pro.problem, paywall == nil {
                    SettingsFootnote(text: Text(problem).foregroundStyle(.red))
                }

                SettingsCard {
                    SettingsRow(symbol: "square.stack.3d.up.fill", title: "我的作品") {
                        Text(pro.isPro ? String(localized: "\(store.ownCount) 件") : "\(store.ownCount) / \(ProStore.freeWorks)")
                            .monospacedDigit()
                    }
                }
                .padding(.top, 28)
                SettingsFootnote(text: Text(pro.isPro ? "示例作品不计在内。" : "免费版最多存放 \(ProStore.freeWorks) 件自己的作品。示例作品可以随意修改，不占额度。"))

                SettingsCard {
                    SettingsRow(symbol: "icloud.fill", title: "iCloud 同步") {
                        Toggle("iCloud 同步", isOn: Binding(get: { pro.cloudOn }, set: { on in
                            if pro.isPro { pro.cloudWanted = on } else if on { paywall = .cloud }
                        }))
                        .labelsHidden()
                    }
                    if pro.cloudOn {
                        SettingsDivider()
                        SettingsRow(symbol: "checkmark.icloud.fill", title: "状态") {
                            Text(cloudStatus)
                                .multilineTextAlignment(.trailing)
                        }
                        if store.cloudState != .unavailable && store.cloudState != .off {
                            SettingsDivider()
                            Button {
                                store.sync()
                            } label: {
                                SettingsRow(symbol: "arrow.triangle.2.circlepath", title: "立即同步") {
                                    if store.cloudState == .syncing { ProgressView() }
                                }
                            }
                            .buttonStyle(SettingsRowButtonStyle())
                            .disabled(store.cloudState == .syncing)
                        }
                    }
                }
                .padding(.top, 28)
                SettingsFootnote(text: Text(cloudFooter))

                SettingsCard {
                    // To the store's page: the system's own question cannot be had on demand.
                    Button {
                        openURL(ReviewPrompt.writeURL)
                    } label: {
                        SettingsRow(symbol: "star.fill", title: "给翰墨评分") {
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .buttonStyle(SettingsRowButtonStyle())
                }
                .padding(.top, 28)

                VStack(spacing: 14) {
                    MadeWithAirBuild()
                    (Text("版本") + Text(verbatim: " \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")"))
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                    // The seal script is another's work, used under a licence that asks for this.
                    Link(destination: SealScript.creditURL) {
                        Text("篆书字体：崇羲篆體 © 中央研究院，CC BY-ND 3.0 TW")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 36)
            }
            .padding(.horizontal, 20)
            .padding(.top, 22)
            .padding(.bottom, 28)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
            .animation(.snappy(duration: 0.3), value: pro.cloudOn)
            .animation(.snappy(duration: 0.3), value: pro.isPro)
        }
        // Ink on a pale desk, pale lettering on a dark one, as in the gallery.
        .environment(\.colorScheme, desk.isLight ? .light : .dark)
        // The sheet lies on the same desk as the gallery behind it.
        .background { WoodSurface().ignoresSafeArea() }
        .onAppear { pro.problem = nil }
        .sheet(item: $paywall, onDismiss: { pro.problem = nil }) { reason in
            PaywallView(reason: reason)
                // Bought on the way to switching syncing on: switch it on.
                .onDisappear { if reason == .cloud, pro.isPro { pro.cloudWanted = true } }
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            Text("设置")
                .font(.system(size: 32, weight: .bold))
            Spacer()
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.primary.opacity(0.08)))
                    .contentShape(Circle())
            }
            .buttonStyle(SettingsPressStyle(scale: 0.9))
            .accessibilityLabel("关闭")
        }
        .padding(.horizontal, 4)
    }

    /// The dark card that opens the page: an invitation to Pro, or the receipt for it.
    @ViewBuilder
    private var proCard: some View {
        if pro.isPro {
            proCardBody(title: "已解锁 Pro") {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(Color(.systemBackground))
            }
            .accessibilityElement(children: .combine)
        } else {
            Button {
                paywall = .general
            } label: {
                proCardBody(title: "升级到 Pro") {
                    if let price = pro.product?.displayPrice {
                        Text(price)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 14)
                            .frame(height: 34)
                            .background(Capsule().fill(Color(.systemBackground)))
                    } else {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Color(.systemBackground).opacity(0.5))
                    }
                }
            }
            .buttonStyle(SettingsPressStyle(scale: 0.97))
        }
    }

    private func proCardBody(title: LocalizedStringKey, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.system(size: 22, weight: .bold, design: .serif))
                    .foregroundStyle(Color(.systemBackground))
                Text("作品不限数量 · 导出书写回放 · iCloud 同步")
                    .font(.system(size: 13))
                    .foregroundStyle(Color(.systemBackground).opacity(0.62))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary)
        .modifier(InkRipple())
        .clipShape(RoundedRectangle(cornerRadius: SettingsCard<EmptyView>.radius, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: SettingsCard<EmptyView>.radius, style: .continuous))
    }

    private var cloudStatus: LocalizedStringKey {
        switch store.cloudState {
        case .off: "正在开启…"
        case .unavailable: "不可用"
        case .syncing: "正在同步…"
        case .waiting: "正在从 iCloud 下载作品…"
        case .idle(let date): "已同步 · \(date.formatted(date: .omitted, time: .shortened))"
        }
    }

    private var cloudFooter: LocalizedStringKey {
        if !pro.isPro { return "Pro 功能。开启后，作品会通过你的 iCloud 在各台设备之间同步。" }
        if pro.cloudOn, store.cloudState == .unavailable {
            return "请在系统设置里登录 iCloud，并为翰墨打开 iCloud 云盘。"
        }
        return "开启后，作品会通过你的 iCloud 在各台设备之间同步。关闭不会删除任何作品。"
    }
}

/// Ripples cross the Pro card from left to right, one after another, as on still ink touched
/// just off its left edge: lettering and all are seen through the moving surface. Nothing
/// moves where motion is turned down, or without shaders.
private struct InkRipple: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var start = Date()

    /// Seconds from one ripple setting out to the next.
    private static let period = 4.2

    func body(content: Content) -> some View {
        if Compat.shaderEffects, !reduceMotion {
            TimelineView(.animation) { context in
                let t = context.date.timeIntervalSince(start).truncatingRemainder(dividingBy: Self.period)
                content.visualEffect { view, proxy in
                    view.layerEffect(
                        ShaderLibrary.inkRipple(.float2(proxy.size), .float2(-proxy.size.width * 0.12, proxy.size.height * 0.5),
                                                .float(t), .float(5), .float(13), .float(3.2), .float(230)),
                        maxSampleOffset: CGSize(width: 8, height: 8))
                }
            }
        } else {
            content
        }
    }
}

/// One soft card holding a few rows.
private struct SettingsCard<Content: View>: View {
    static var radius: CGFloat { 24 }

    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            // A wash of the lettering's colour, so a card shows on any desk.
            .background(Color.primary.opacity(0.055))
            .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
    }
}

/// A row: a tile, a title, and whatever sits at the trailing edge.
private struct SettingsRow<Trailing: View>: View {
    let symbol: String
    let title: LocalizedStringKey
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 32, height: 32)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.primary)
            Spacer(minLength: 12)
            trailing
                .font(.system(size: 16))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 60)
        .contentShape(Rectangle())
    }
}

/// The hairline between rows, starting where the titles do.
private struct SettingsDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color(.separator).opacity(0.6))
            .frame(height: 1 / UIScreen.main.scale)
            .padding(.leading, 62)
    }
}

/// The small print under a card.
private struct SettingsFootnote: View {
    let text: Text

    var body: some View {
        text
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16)
            .padding(.top, 10)
    }
}

/// A row that can be pressed darkens under the finger.
private struct SettingsRowButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.primary.opacity(configuration.isPressed ? 0.06 : 0))
            .opacity(isEnabled ? 1 : 0.5)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// A card or a round button gives a little under the finger.
private struct SettingsPressStyle: ButtonStyle {
    let scale: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: configuration.isPressed)
    }
}
