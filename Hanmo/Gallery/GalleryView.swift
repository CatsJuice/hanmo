import SwiftUI

/// 作品集：每件作品是一张摊在桌上的纸。
struct GalleryView: View {
    @EnvironmentObject private var store: ArtworkStore
    let onOpen: (Artwork) -> Void

    @State private var creating = false
    @State private var renaming: Artwork?
    @State private var newTitle = ""
    @State private var deleting: Artwork?

    @AppStorage("deskMaterial") private var materialID = "walnut"
    private var cream: Color { DeskMaterial.find(materialID).textColor }

    var body: some View {
        ZStack {
            WoodSurface().ignoresSafeArea()
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text("翰墨")
                        .font(.system(size: 40, weight: .bold, design: .serif))
                        .foregroundStyle(cream)
                    Text("\(store.works.count) 件作品")
                        .font(.system(size: 14, design: .serif))
                        .foregroundStyle(cream.opacity(0.55))
                        .padding(.leading, 8)
                    Spacer()
                    Button {
                        creating = true
                    } label: {
                        Label("铺纸", systemImage: "plus")
                            .font(.system(size: 16, weight: .semibold, design: .serif))
                            .padding(.horizontal, 18)
                            .frame(height: 44)
                            .background(Capsule().fill(cream))
                            .foregroundStyle(DeskMaterial.find(materialID).isLight ? Color(red: 0.96, green: 0.94, blue: 0.9) : Color(red: 0.2, green: 0.12, blue: 0.07))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 36)
                .padding(.top, 34)
                .padding(.bottom, 12)

                if store.works.isEmpty {
                    VStack(spacing: 14) {
                        Spacer()
                        Text("案上无纸")
                            .font(.system(size: 26, weight: .semibold, design: .serif))
                            .foregroundStyle(cream.opacity(0.85))
                        Text("点右上角「铺纸」，开始第一幅字。")
                            .font(.system(size: 15, design: .serif))
                            .foregroundStyle(cream.opacity(0.55))
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 230, maximum: 320), spacing: 34)], spacing: 38) {
                            ForEach(store.works) { work in
                                card(work)
                            }
                        }
                        .padding(36)
                    }
                }
            }
        }
        .sheet(isPresented: $creating) {
            NewWorkSheet { work in
                creating = false
                onOpen(work)
            }
        }
        .alert("重命名", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("作品名", text: $newTitle)
            Button("好") {
                if var work = renaming, !newTitle.trimmingCharacters(in: .whitespaces).isEmpty {
                    work.title = newTitle
                    store.update(work)
                }
                renaming = nil
            }
            Button("取消", role: .cancel) { renaming = nil }
        }
        .confirmationDialog("删除「\(deleting?.title ?? "")」？此操作无法撤销",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let work = deleting { store.delete(work) }
                deleting = nil
            }
            Button("取消", role: .cancel) { deleting = nil }
        }
    }

    private func card(_ work: Artwork) -> some View {
        Button {
            onOpen(work)
        } label: {
            VStack(spacing: 12) {
                ZStack {
                    if let image = store.thumbnail(for: work) {
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                    } else {
                        Rectangle()
                            .fill(work.paper.tint.color)
                            .aspectRatio(work.widthCM / work.heightCM, contentMode: .fit)
                    }
                }
                .shadow(color: .black.opacity(0.55), radius: 8, x: 3, y: 6)
                .frame(height: 210)
                VStack(spacing: 3) {
                    Text(work.title)
                        .font(.system(size: 16, weight: .semibold, design: .serif))
                        .foregroundStyle(cream)
                        .lineLimit(1)
                    Text("\(work.paper.name) · \(Int(work.widthCM))×\(Int(work.heightCM)) · \(work.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.system(size: 12))
                        .foregroundStyle(cream.opacity(0.5))
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                newTitle = work.title
                renaming = work
            } label: {
                Label("重命名", systemImage: "pencil")
            }
            Button(role: .destructive) {
                deleting = work
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }
}

struct NewWorkSheet: View {
    @EnvironmentObject private var store: ArtworkStore
    @Environment(\.dismiss) private var dismiss
    let onCreate: (Artwork) -> Void

    @State private var title = ""
    @State private var paperID = "sheng"
    @State private var guide = GuideConfig()
    @State private var widthCM: Double = 46
    @State private var heightCM: Double = 34

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    TextField("作品名（可不填）", text: $title)
                        .font(.system(size: 17, design: .serif))
                        .padding(.horizontal, 12)
                        .frame(height: 44)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06)))
                    PaperSizeOptions(widthCM: $widthCM, heightCM: $heightCM)
                    PaperOptions(paperID: $paperID, guide: $guide)
                }
                .padding(24)
            }
            .navigationTitle("铺一张纸")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("开始写") {
                        let name = title.trimmingCharacters(in: .whitespaces)
                        let work = store.create(title: name.isEmpty ? "未命名 \(store.works.count + 1)" : name,
                                                paperID: paperID,
                                                size: PaperSize(name: "", widthCM: widthCM, heightCM: heightCM),
                                                guide: guide)
                        onCreate(work)
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }
}
