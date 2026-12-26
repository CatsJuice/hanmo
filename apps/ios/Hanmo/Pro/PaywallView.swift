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

    @EnvironmentObject private var pro: ProStore
    @Environment(\.dismiss) private var dismiss

    private static let features: [(symbol: String, title: LocalizedStringKey, detail: LocalizedStringKey)] = [
        ("square.stack.3d.up", "作品不限数量", "免费版最多 \(ProStore.freeWorks) 件，示例作品不占额度"),
        ("film", "导出书写回放", "把一笔一画的书写过程存成视频"),
        ("icloud", "iCloud 同步", "作品在你的各台设备之间保持一致"),
        ("seal", "刻自己的印章", "打上名号或闲章，朱文白文、方印长印"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button {
                    dismiss()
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

            ScrollView {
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
                .padding(.top, 6)
            }
            .scrollBounceBehavior(.basedOnSize)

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

                    Button("恢复购买") { Task { await pro.restore() } }
                        .font(.system(size: 15))
                        .disabled(pro.busy)
                }
                Text("一次性购买，不是订阅，不会自动续费。")
                    .font(.system(size: 12))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.tertiary)
            }
            .padding(.top, 16)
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
        .onChanged(of: pro.isPro) { if $0 { dismiss() } }
    }
}
