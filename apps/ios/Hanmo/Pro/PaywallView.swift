import SwiftUI

/// What brought the user to the paywall, said at the top of it.
enum PaywallReason: String, Identifiable {
    case general, works, export, cloud, decor, seal
    var id: String { rawValue }

    var line: LocalizedStringKey {
        switch self {
        case .general: "一次买断，永久使用"
        case .works: "免费版最多存放 \(ProStore.freeWorks) 件自己的作品"
        case .export: "导出书写回放视频是 Pro 功能"
        case .cloud: "iCloud 同步是 Pro 功能"
        case .decor: "精致装饰素材是 Pro 功能"
        case .seal: "刻自己的印章是 Pro 功能"
        }
    }
}

/// 支付页：翰墨 Pro 是什么，多少钱，买下或恢复。
struct PaywallView: View {
    var reason = PaywallReason.general
    /// Given where the page is a step on the way in, as at the end of the welcome, rather than
    /// a sheet over something: the way past it, which is then offered in so many words too.
    var notNow: (() -> Void)?

    @EnvironmentObject private var pro: ProStore
    @Environment(\.dismiss) private var dismiss

    private static let features: [(symbol: String, title: LocalizedStringKey, detail: LocalizedStringKey)] = [
        ("square.stack.3d.up", "作品不限数量", "免费版最多 \(ProStore.freeWorks) 件，示例作品不占额度"),
        ("film", "导出书写回放", "把一笔一画的书写过程存成视频"),
        ("icloud", "iCloud 同步", "作品在你的各台设备之间保持一致"),
        ("seal", "刻自己的印章", "打上名号或闲章，朱文白文、方印长印"),
    ]

    /// How wide the page is, as a step on the way in.
    @State private var width: CGFloat = 0
    /// The widest a single column of it is, and the least width that takes two.
    private static let column: CGFloat = 424
    private static let wide: CGFloat = 720

    var body: some View {
        Group {
            if notNow != nil {
                // A step on the way in stands on a page of its own, with no sheet to fill:
                // what Pro is and what it costs are kept together in the middle of it, and
                // only scroll where the screen is too short to hold them.
                // A screen wide and short, as the inside of a Duo is, has them side by side
                // before it will scroll them.
                Group {
                    if width >= Self.wide {
                        ViewThatFits(in: .vertical) {
                            stacked
                            HStack(alignment: .center, spacing: 48) {
                                what
                                offer
                            }
                            .frame(maxWidth: 860)
                            filling.frame(maxWidth: Self.column)
                        }
                    } else {
                        ViewThatFits(in: .vertical) {
                            stacked
                            filling.frame(maxWidth: Self.column)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            } else {
                filling
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 18)
        .padding(.bottom, 22)
        .task { await pro.loadProduct() }
        .onAppear {
            pro.problem = nil
            // Whatever comes of it, this is not the visit to ask for a rating in.
            ReviewPrompt.trouble()
        }
        // Bought: nothing left to ask.
        .onChanged(of: pro.isPro) { if $0 { close() } }
    }

    /// What Pro is, over what it costs: the page as a step on the way in has it, where there
    /// is height for both.
    private var stacked: some View {
        VStack(spacing: 36) {
            what
            offer
        }
        .frame(maxWidth: Self.column)
    }

    /// The page as a sheet has it: the offer at the bottom, what Pro is scrolling above it.
    private var filling: some View {
        VStack(spacing: 0) {
            if notNow == nil {
                HStack {
                    Spacer()
                    Button {
                        close()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 32, height: 32)
                            .background(Circle().fill(Color.primary.opacity(0.07)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭")
                }
            }

            ScrollView {
                what
                    .padding(.top, 6)
                    // As much room under it as the fade below is tall: scrolled to its end,
                    // or short enough not to scroll, nothing of it is under the fade.
                    .padding(.bottom, Self.fade)
            }
            .scrollBounceBehavior(.basedOnSize)
            // Where there is more of it than the screen holds, it thins out towards the
            // offer rather than being cut off square above it.
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: Self.fade)
                }
            }

            offer
        }
    }

    /// How far up from the offer the scrolling page above it fades.
    private static let fade: CGFloat = 20

    private var what: some View {
        VStack(spacing: 0) {
            Text("翰墨 Pro")
                .font(.system(size: 38, weight: .bold, design: .serif))
            Text(reason.line)
                .font(.system(size: 16, design: .serif))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 8)

            VStack(alignment: .leading, spacing: 20) {
                ForEach(Self.features, id: \.symbol) { feature in
                    HStack(alignment: .top, spacing: 16) {
                        Image(systemName: feature.symbol)
                            .font(.system(size: 20, weight: .medium))
                            .frame(width: 30)
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(feature.title)
                                .font(.system(size: 17, weight: .semibold, design: .serif))
                            Text(feature.detail)
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(22)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(.top, 28)
        }
    }

    private var offer: some View {
        VStack(spacing: 12) {
            if let problem = pro.problem {
                Text(problem)
                    .font(.system(size: 13))
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if pro.isPro {
                Label("已解锁 Pro", systemImage: "checkmark.seal.fill")
                    .font(.system(size: 17, weight: .semibold, design: .serif))
                    .frame(maxWidth: .infinity, minHeight: 52)
            } else {
                if let product = pro.product {
                    // The price, as the App Store gives it for this storefront, is always
                    // on the page before anything can be bought.
                    VStack(spacing: 2) {
                        Text(product.displayPrice)
                            .font(.system(size: 30, weight: .bold, design: .serif))
                        Text("一次买断 · 永久使用")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.bottom, 4)
                    .accessibilityElement(children: .combine)
                    Button {
                        Task { await pro.buy() }
                    } label: {
                        HStack(spacing: 8) {
                            if pro.busy { ProgressView().tint(Color(.systemBackground)) }
                            Text("\(product.displayPrice) 买断解锁")
                                .font(.system(size: 17, weight: .semibold, design: .serif))
                        }
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(Capsule().fill(Color.primary.opacity(pro.busy ? 0.5 : 0.88)))
                        .foregroundStyle(Color(.systemBackground))
                    }
                    .buttonStyle(.plain)
                    .disabled(pro.busy)
                } else if pro.productMissing {
                    // Without a price there is nothing to offer: say so, and ask again.
                    Text("暂时获取不到价格，请检查网络后重试。")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                    Button {
                        Task { await pro.loadProduct() }
                    } label: {
                        Text("重试")
                            .font(.system(size: 17, weight: .semibold, design: .serif))
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(Capsule().fill(Color.primary.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                } else {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在获取价格…").font(.system(size: 14)).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 52)
                }

                // The way past, where the page is a step on the way in: a button of the same
                // shape as the one that buys, and quieter, straight under it.
                if notNow != nil {
                    Button {
                        close()
                    } label: {
                        Text("以后再说")
                            .font(.system(size: 17, weight: .semibold, design: .serif))
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(Capsule().fill(Color.primary.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .disabled(pro.busy)
                }

                Button("恢复购买") { Task { await pro.restore() } }
                    .font(.system(size: 15))
                    .disabled(pro.busy)
            }
            Text("一次性购买，不是订阅，不会自动续费。")
                .font(.system(size: 12))
                .multilineTextAlignment(.center)
                .foregroundStyle(.tertiary)
        }
    }

    private func close() {
        if let notNow { notNow() } else { dismiss() }
    }
}
