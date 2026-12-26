import SwiftUI

/// 设置：Pro、作品额度、iCloud 同步。
struct SettingsView: View {
    @EnvironmentObject private var store: ArtworkStore
    @EnvironmentObject private var pro: ProStore
    @Environment(\.dismiss) private var dismiss

    @State private var paywall: PaywallReason?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if pro.isPro {
                        Label("已解锁 Pro", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.primary)
                    } else {
                        Button {
                            paywall = .general
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("升级到 Pro")
                                        .font(.system(size: 17, weight: .semibold))
                                    Text("作品不限数量 · 导出书写回放 · iCloud 同步")
                                        .font(.system(size: 13))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let price = pro.product?.displayPrice {
                                    Text(price).foregroundStyle(.secondary)
                                }
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Button("恢复购买") { Task { await pro.restore() } }
                            .disabled(pro.busy)
                    }
                } header: {
                    Text("翰墨 Pro")
                } footer: {
                    if let problem = pro.problem, paywall == nil { Text(problem).foregroundStyle(.red) }
                }

                Section {
                    LabeledContent("我的作品") {
                        Text(pro.isPro ? String(localized: "\(store.ownCount) 件") : "\(store.ownCount) / \(ProStore.freeWorks)")
                            .monospacedDigit()
                    }
                } header: {
                    Text("作品")
                } footer: {
                    Text(pro.isPro ? "示例作品不计在内。" : "免费版最多存放 \(ProStore.freeWorks) 件自己的作品。示例作品可以随意修改，不占额度。")
                }

                Section {
                    Toggle("iCloud 同步", isOn: Binding(get: { pro.cloudOn }, set: { on in
                        if pro.isPro { pro.cloudWanted = on } else if on { paywall = .cloud }
                    }))
                    if pro.cloudOn {
                        LabeledContent("状态") { Text(cloudStatus) }
                        if store.cloudState != .unavailable && store.cloudState != .off {
                            Button("立即同步") { store.sync() }
                                .disabled(store.cloudState == .syncing)
                        }
                    }
                } header: {
                    Text("同步")
                } footer: {
                    Text(cloudFooter)
                }

                Section("关于") {
                    LabeledContent("版本", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                }

                Section {
                    MadeWithAirBuild()
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.fontWeight(.semibold)
                }
            }
        }
        .onAppear { pro.problem = nil }
        .sheet(item: $paywall, onDismiss: { pro.problem = nil }) { reason in
            PaywallView(reason: reason)
                // Bought on the way to switching syncing on: switch it on.
                .onDisappear { if reason == .cloud, pro.isPro { pro.cloudWanted = true } }
        }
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
