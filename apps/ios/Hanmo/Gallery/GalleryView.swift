import SwiftUI

/// 作品集：每件作品是一张摊在桌上的纸，可以收进文件夹。
struct GalleryView: View {
    @EnvironmentObject private var store: ArtworkStore
    @EnvironmentObject private var pro: ProStore
    /// Thumbnails report where they are, as the source of the zoom into the desk.
    @ObservedObject var frames: ThumbnailFrames
    let onOpen: (Artwork) -> Void

    @State private var creating = false
    @State private var created: Artwork?
    @State private var renaming: Artwork?
    @State private var newTitle = ""
    @State private var deleting: Artwork?

    /// The folder being looked into; nil on the top level.
    @State private var folderID: UUID?
    @State private var namingFolder = false
    @State private var renamingFolder: WorkFolder?
    @State private var folderName = ""
    @State private var dropTarget: UUID?

    @State private var selecting = false
    @State private var selection: Set<UUID> = []
    @State private var confirmingDelete = false
    @State private var showingSettings = false
    @State private var paywall: PaywallReason?
    /// A work being played back, with how it was written.
    @State private var replay: (work: Artwork, recording: InkRecording)?

    /// Sheets packed in columns at their own proportions, without captions, instead of the
    /// captioned grid.
    @AppStorage("galleryWaterfall") private var waterfall = true

    @Environment(\.horizontalSizeClass) private var sizeClass
    @CurrentDesk private var desk
    private var cream: Color { desk.textColor }
    private var scheme: ColorScheme { desk.isLight ? .light : .dark }

    private var folder: WorkFolder? { store.folders.first { $0.id == folderID } }
    private var shownWorks: [Artwork] { store.shown(in: folder?.id) }
    private var shownFolders: [WorkFolder] { folder == nil ? store.folders : [] }

    var body: some View {
        NavigationStack {
            content
                .background { WoodSurface().ignoresSafeArea() }
                .galleryBarEdge()
                .navigationTitle(navTitle)
                .toolbarTitleDisplayMode(.inlineLarge)
                .modifier(Subtitle(text: selecting ? nil : Text("\(shownWorks.count) 件作品")))
                .toolbar { toolbar }
                .tint(cream)
        }
        // The bar takes its tone from the desk: light on a dark desk. Not the sheets below.
        .environment(\.colorScheme, scheme)
        .onChanged(of: store.works) { works in
            let valid = Set(works.map(\.id))
            if !selection.isSubset(of: valid) { selection.formIntersection(valid) }
        }
        .fullScreenCover(isPresented: Binding(get: { replay != nil }, set: { if !$0 { replay = nil } })) {
            if let replay {
                PlaybackView(artwork: replay.work, recording: replay.recording) { self.replay = nil }
            }
        }
        .sheet(isPresented: $creating, onDismiss: {
            // The desk is presented over the gallery, so wait for this sheet to be gone.
            if let work = created { onOpen(work) }
            created = nil
        }) {
            NewWorkSheet { work in
                var work = work
                if let id = folder?.id {
                    work.folderID = id
                    store.update(work)
                }
                created = work
                creating = false
            }
            .sheetEditorSizing()
        }
        .sheet(isPresented: $showingSettings) { SettingsView() }
        .sheet(item: $paywall) { PaywallView(reason: $0) }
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
        .alert(renamingFolder == nil ? "新建文件夹" : "重命名文件夹", isPresented: $namingFolder) {
            TextField("文件夹名", text: $folderName)
            Button("好") {
                let name = folderName.trimmingCharacters(in: .whitespaces)
                if let target = renamingFolder {
                    if !name.isEmpty { store.renameFolder(target.id, to: name) }
                } else {
                    store.createFolder(name: name.isEmpty ? String(localized: "文件夹 \(store.folders.count + 1)") : name)
                }
                renamingFolder = nil
            }
            Button("取消", role: .cancel) { renamingFolder = nil }
        }
    }

    @ViewBuilder
    private var content: some View {
        if shownWorks.isEmpty && shownFolders.isEmpty {
            VStack(spacing: 14) {
                Text(folder == nil ? "案上无纸" : "文件夹是空的")
                    .font(.system(size: 26, weight: .semibold, design: .serif))
                    .foregroundStyle(cream.opacity(0.85))
                Text(folder == nil ? "点右上角「铺纸」，开始第一幅字。" : "把作品拖到文件夹上，或在这里铺一张新纸。")
                    .font(.system(size: 15, design: .serif))
                    .foregroundStyle(cream.opacity(0.55))
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                // One layout for both views, so every card keeps its identity and
                // slides to its new place when the view is switched.
                GalleryLayout(waterfall: waterfall, phone: compact) {
                    ForEach(shownFolders) { folderCard($0) }
                    ForEach(shownWorks) { card($0) }
                }
                // Side margins are the ones the bar's large title stands on (16 narrow, 20 wide),
                // so the cards line up under it.
                .padding(.horizontal, compact ? 16 : 20)
                .padding(.vertical, compact ? 16 : 24)
                .animation(.spring(duration: ProcessInfo.processInfo.arguments.contains("-slowTransitions") ? 8 : 0.55, bounce: 0.14), value: waterfall)
            }
        }
    }

    // MARK: Toolbar

    private var compact: Bool { sizeClass == .compact }

    private var navTitle: Text {
        if selecting { return Text("已选 \(selection.count) 件") }
        if let folder { return Text(verbatim: folder.name) }
        return Text(verbatim: "翰墨")
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if folder != nil {
            ToolbarItem(placement: .topBarLeading) {
                // Also a drop target: dragging a work here takes it out of the folder.
                Button { leaveFolder() } label: { Label("返回作品集", systemImage: "chevron.left") }
                    .dropDestination(for: String.self) { ids, _ in
                        move(ids, to: nil)
                    }
            }
        }
        if selecting {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    if folder != nil {
                        Button {
                            finish { store.move(selection, to: nil) }
                        } label: {
                            Label("移出文件夹", systemImage: "arrow.up.left")
                        }
                    }
                    ForEach(store.folders.filter { $0.id != folder?.id }) { target in
                        Button {
                            finish { store.move(selection, to: target.id) }
                        } label: {
                            Label(target.name, systemImage: "folder")
                        }
                    }
                    Button {
                        let target = store.createFolder(name: String(localized: "文件夹 \(store.folders.count + 1)"))
                        finish { store.move(selection, to: target.id) }
                    } label: {
                        Label("新建文件夹并移入", systemImage: "folder.badge.plus")
                    }
                } label: {
                    Label("移动", systemImage: "folder")
                }
                .disabled(selection.isEmpty)
                Button {
                    confirmingDelete = true
                } label: {
                    Label("删除", systemImage: "trash")
                }
                .disabled(selection.isEmpty)
                .confirmationDialog("删除选中的 \(selection.count) 件作品？此操作无法撤销", isPresented: $confirmingDelete, titleVisibility: .visible) {
                    Button("删除", role: .destructive) { finish { store.delete(selection) } }
                    Button("取消", role: .cancel) {}
                }
                Button {
                    finish {}
                } label: {
                    Label("完成", systemImage: "checkmark")
                }
            }
        } else {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if foldsIntoMenu {
                    // Before iOS 27 a narrow bar does not overflow by itself: the rest go under one button.
                    Menu {
                        settingsButton
                        layoutButton
                        folderButton
                    } label: {
                        Label("更多", systemImage: "ellipsis")
                    }
                } else {
                    settingsButton
                    layoutButton
                    folderButton
                }
                if !shownWorks.isEmpty {
                    Button {
                        selecting = true
                    } label: {
                        Label("选择", systemImage: "checkmark.circle")
                    }
                }
                Button {
                    // The free plan holds only so many works of one's own.
                    if pro.canAdd(to: store.ownCount) { creating = true } else { paywall = .works }
                } label: {
                    Label("铺纸", systemImage: "plus")
                }
            }
        }
    }

    /// Whether the narrow bar's extra buttons go under a menu of our own; from iOS 27 the
    /// system overflows the bar by itself, all in one list.
    private var foldsIntoMenu: Bool {
        if #available(iOS 27, *) { return false }
        return compact
    }

    private var settingsButton: some View {
        Button { showingSettings = true } label: { Label("设置", systemImage: "gearshape") }
    }

    @ViewBuilder
    private var layoutButton: some View {
        if !(shownWorks.isEmpty && shownFolders.isEmpty) {
            Button {
                waterfall.toggle()
            } label: {
                Label(waterfall ? "切换到网格视图" : "切换到瀑布流视图",
                      systemImage: waterfall ? "square.grid.2x2" : "rectangle.3.group")
            }
        }
    }

    @ViewBuilder
    private var folderButton: some View {
        if folder == nil {
            Button {
                renamingFolder = nil
                folderName = ""
                namingFolder = true
            } label: {
                Label("新建文件夹", systemImage: "folder.badge.plus")
            }
        }
    }

    private func finish(_ action: () -> Void) {
        withAnimation(.spring(duration: 0.35)) {
            action()
            selecting = false
            selection = []
        }
    }

    private func leaveFolder() {
        withAnimation(.spring(duration: 0.35)) {
            folderID = nil
            selecting = false
            selection = []
        }
    }

    /// Moves dragged works (their ids as strings) into a folder, or out to the top level.
    private func move(_ ids: [String], to target: UUID?) -> Bool {
        let works = Set(ids.compactMap(UUID.init(uuidString:)))
        guard !works.isEmpty else { return false }
        withAnimation(.spring(duration: 0.35)) { store.move(works, to: target) }
        return true
    }

    // MARK: Cards

    /// Captions go at once when the cards start to move and come back once they have landed,
    /// so they are never seen trailing after their sheets.
    private var captionFade: Animation {
        let slow: Double = ProcessInfo.processInfo.arguments.contains("-slowTransitions") ? 14 : 1
        return waterfall ? .easeOut(duration: 0.12 * slow) : .easeIn(duration: 0.22 * slow).delay(0.3 * slow)
    }

    private func thumbnail(_ work: Artwork) -> some View {
        ZStack {
            if let part = work.couplet {
                CoupletThumbnail(sheets: store.members(of: work), spec: part.spec)
            } else if let image = store.thumbnail(for: work) {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Rectangle()
                    .fill(work.paper.tint.color)
                    .aspectRatio(work.widthCM / work.heightCM, contentMode: .fit)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func caption(_ work: Artwork) -> String {
        if let part = work.couplet {
            if part.spec.single { return "\(work.paper.localizedName) · " + String(localized: "斗方") }
            return "\(work.paper.localizedName) · " + String(localized: "\(part.spec.chars) 言对联")
        }
        return "\(work.paper.localizedName) · \(Int(work.widthCM))×\(Int(work.heightCM))"
    }

    private func card(_ work: Artwork) -> some View {
        let selected = selection.contains(work.id)
        return VStack(spacing: waterfall ? 0 : 12) {
            thumbnail(work)
                .overlay(alignment: .topLeading) {
                    if store.isSample(work) { SampleMark() }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.rects[work.id] = $0 }
                // The sheet itself is in flight to or from the desk.
                .opacity(frames.flying == work.id ? 0 : 1)
                .animation(nil, value: frames.flying)
                // Packed close together, the sheets want a fainter, tighter shadow.
                .shadow(color: .black.opacity(waterfall ? 0.13 : 0.2), radius: waterfall ? 1 : 3, x: 0, y: waterfall ? 1 : 2)
                .overlay(alignment: .bottomTrailing) {
                    if selecting {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 26, weight: .medium))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, selected ? Color.accentColor : Color.black.opacity(0.25))
                            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                            .padding(8)
                    }
                }
                .overlay {
                    if let progress = store.preparing[work.id] {
                        PreparingVeil(progress: progress)
                    }
                }
                .animation(.easeOut(duration: 0.3), value: store.preparing[work.id] == nil)
                // In the waterfall the sheet takes the column's width and its own height.
                .frame(height: waterfall ? nil : 210)
            // The caption stays with its card and folds away, rather than being left behind.
            VStack(spacing: 3) {
                Text(work.title)
                    .font(.system(size: 16, weight: .semibold, design: .serif))
                    .foregroundStyle(cream)
                    .lineLimit(1)
                Text(verbatim: "\(caption(work)) · \(work.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.system(size: 12))
                    .foregroundStyle(cream.opacity(0.5))
                    .lineLimit(1)
            }
            .frame(height: waterfall ? 0 : nil, alignment: .top)
            .opacity(waterfall ? 0 : 1)
            .animation(captionFade, value: waterfall)
            .accessibilityHidden(waterfall)
        }
        .opacity(selecting && !selected ? 0.75 : 1)
        .contentShape(Rectangle())
        .onTapGesture {
            // Its ink is still being written.
            guard store.preparing[work.id] == nil else { return }
            if selecting {
                if selected { selection.remove(work.id) } else { selection.insert(work.id) }
            } else {
                onOpen(work)
            }
        }
        .draggable(work.id.uuidString) {
            // The picture carried under the finger is drawn outside the gallery: on iOS 17 it has
            // none of the gallery's environment, and a couplet's picture asks for the store.
            thumbnail(work).frame(width: 150).environmentObject(store)
        }
        .contextMenu {
            // Not until its ink is down.
            if store.preparing[work.id] == nil {
                Button {
                    newTitle = work.title
                    renaming = work
                } label: {
                    Label("重命名", systemImage: "pencil")
                }
                if work.replayable == true {
                    Button {
                        if let recording = store.loadRecording(for: work), recording.isReplayable {
                            replay = (work, recording)
                        }
                    } label: {
                        Label("书写回放", systemImage: "play.circle")
                    }
                }
                Button {
                    guard pro.canAdd(to: store.ownCount) else {
                        paywall = .works
                        return
                    }
                    withAnimation(.spring(duration: 0.4, bounce: 0.15)) { _ = store.duplicate(work) }
                } label: {
                    Label("复制一份", systemImage: "plus.square.on.square")
                }
                Button {
                    selecting = true
                    selection.insert(work.id)
                } label: {
                    Label("选择", systemImage: "checkmark.circle")
                }
                if work.folderID != nil {
                    Button {
                        _ = move([work.id.uuidString], to: nil)
                    } label: {
                        Label("移出文件夹", systemImage: "arrow.up.left")
                    }
                }
                Button(role: .destructive) {
                    deleting = work
                } label: {
                    Label("删除", systemImage: "trash")
                }
            }
        }
        // Hung on the work itself: on an iPad the question comes up as a popover, and one hung on
        // the whole gallery has nowhere to show.
        .confirmationDialog("删除「\(work.title)」？此操作无法撤销",
                            isPresented: Binding(get: { deleting?.id == work.id }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                store.delete(work)
                deleting = nil
            }
            Button("取消", role: .cancel) { deleting = nil }
        }
    }

    /// A folder standing on the desk: a tabbed back, the first sheets tucked in, and a frosted
    /// glass front they show through. The front tips forward while something is dragged over it.
    private func folderArt(_ inside: [Artwork], open: Bool) -> some View {
        GeometryReader { geo in
            let h = geo.size.height
            let w = min(geo.size.width, h * 1.32)
            let frontHeight = h * 0.82
            // The same outline as the back, without the tab, so the corners sit on each other.
            let front = FolderBack(tab: 0.4, tabHeight: 0, radius: 18)
            let back = FolderBack(tab: 0.4, tabHeight: 22, radius: 18)
            let sheets = Array(inside.prefix(3).reversed())
            // The newest sheet in front, the others fanned out behind it.
            let pile = ZStack(alignment: .bottom) {
                ForEach(Array(sheets.enumerated()), id: \.element.id) { i, work in
                    let k = CGFloat(sheets.count - 1 - i)
                    let side: CGFloat = k == 1 ? -1 : 1
                    thumbnail(work)
                        .shadow(color: .black.opacity(0.22), radius: 2, y: 1)
                        .frame(width: w * 0.66, height: h * 0.62, alignment: .bottom)
                        .rotationEffect(.degrees(Double(k == 0 ? 0 : side * 7)), anchor: .bottom)
                        .offset(x: k == 0 ? 0 : side * w * 0.11, y: -h * (open ? 0.36 : 0.29) + k * 5)
                }
            }
            .frame(width: w, height: h, alignment: .bottom)
            ZStack(alignment: .bottom) {
                back.fill(.regularMaterial)
                    .overlay(back.fill(cream.opacity(0.10)))
                    .overlay(back.stroke(cream.opacity(0.18), lineWidth: 1))
                    .shadow(color: .black.opacity(0.16), radius: 5, y: 3)
                pile
                // Frosted glass: what stands behind it, softened, under a milky sheen.
                Color.clear
                    .frame(width: w, height: h)
                    // Nothing shows through the panel itself: everything behind it is redrawn
                    // out of focus, so it stays frosted when the panel tips open.
                    .background(RGB((desk.light.r + desk.dark.r) / 2, (desk.light.g + desk.dark.g) / 2, (desk.light.b + desk.dark.b) / 2).color)
                    .overlay {
                        ZStack(alignment: .bottom) {
                            back.fill(cream.opacity(0.16))
                            back.stroke(cream.opacity(0.3), lineWidth: 2)
                            pile
                        }
                        .blur(radius: 4)
                    }
                    .overlay(LinearGradient(colors: [.white.opacity(0.26), .white.opacity(0.08)], startPoint: .center, endPoint: .bottom))
                    .mask(alignment: .bottom) { front.frame(height: frontHeight) }
                    .overlay(alignment: .bottom) {
                        front.stroke(LinearGradient(colors: [.white.opacity(0.75), .white.opacity(0.12)], startPoint: .top, endPoint: .bottom), lineWidth: 1)
                            .frame(height: frontHeight)
                    }
                    .overlay(alignment: .bottom) {
                        if inside.isEmpty {
                            Image(systemName: "tray")
                                .font(.system(size: 30, weight: .light))
                                .foregroundStyle(cream.opacity(0.35))
                                .frame(height: frontHeight)
                        }
                    }
                    .shadow(color: .black.opacity(0.16), radius: 4, y: -1)
                    .rotation3DEffect(.degrees(open ? -28 : 0), axis: (x: 1, y: 0, z: 0), anchor: .bottom, perspective: 0.5)
            }
            .frame(width: w, height: h)
            .frame(maxWidth: .infinity)
            .environment(\.colorScheme, scheme)
            .animation(.spring(duration: 0.35, bounce: 0.25), value: open)
        }
    }

    /// A folder in the waterfall: a square tray showing its first four sheets, two by two.
    private func folderTile(_ inside: [Artwork]) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        return VStack(spacing: 10) {
            ForEach(0..<2, id: \.self) { row in
                HStack(spacing: 10) {
                    ForEach(0..<2, id: \.self) { col in
                        let i = row * 2 + col
                        // Each sheet cropped to a square, so the four sit in an even grid.
                        let cell = RoundedRectangle(cornerRadius: 8, style: .continuous)
                        Color.clear
                            .aspectRatio(1, contentMode: .fit)
                            .overlay {
                                if i < inside.count {
                                    if let image = store.thumbnail(for: inside[i]) {
                                        Image(uiImage: image).resizable().scaledToFill()
                                    } else {
                                        inside[i].paper.tint.color
                                    }
                                } else if !inside.isEmpty {
                                    cream.opacity(0.07)
                                }
                            }
                            .clipShape(cell)
                            .shadow(color: .black.opacity(i < inside.count ? 0.13 : 0), radius: 1, y: 1)
                    }
                }
            }
        }
        .padding(14)
        .background(shape.fill(.regularMaterial))
        .overlay(shape.fill(cream.opacity(0.08)))
        .overlay(shape.strokeBorder(cream.opacity(0.2), lineWidth: 1))
        .overlay {
            if inside.isEmpty {
                Image(systemName: "tray")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(cream.opacity(0.35))
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .shadow(color: .black.opacity(0.1), radius: 1.5, y: 1)
        .environment(\.colorScheme, scheme)
    }

    private func folderCard(_ item: WorkFolder) -> some View {
        let inside = store.shown(in: item.id)
        let targeted = dropTarget == item.id
        let swap = AnyTransition.opacity.combined(with: .scale(scale: 0.9))
        return VStack(spacing: waterfall ? 0 : 12) {
            ZStack {
                if waterfall {
                    folderTile(inside)
                        .accessibilityLabel("文件夹 \(item.name)")
                        .transition(swap)
                } else {
                    folderArt(inside, open: targeted || ProcessInfo.processInfo.arguments.contains("-folderOpen"))
                        .frame(height: 210)
                        .transition(swap)
                }
            }
            .scaleEffect(targeted ? 1.04 : 1)
            .animation(.spring(duration: 0.25), value: targeted)
            VStack(spacing: 3) {
                Text(item.name)
                    .font(.system(size: 16, weight: .semibold, design: .serif))
                    .foregroundStyle(cream)
                    .lineLimit(1)
                Text("\(inside.count) 件作品")
                    .font(.system(size: 12))
                    .foregroundStyle(cream.opacity(0.5))
            }
            .frame(height: waterfall ? 0 : nil, alignment: .top)
            .opacity(waterfall ? 0 : 1)
            .animation(captionFade, value: waterfall)
            .accessibilityHidden(waterfall)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard !selecting else { return }
            withAnimation(.spring(duration: 0.35)) { folderID = item.id }
        }
        .dropDestination(for: String.self) { ids, _ in
            move(ids, to: item.id)
        } isTargeted: { dropTarget = $0 ? item.id : (dropTarget == item.id ? nil : dropTarget) }
        .contextMenu {
            Button {
                renamingFolder = item
                folderName = item.name
                namingFolder = true
            } label: {
                Label("重命名", systemImage: "pencil")
            }
            Button(role: .destructive) {
                withAnimation(.spring(duration: 0.35)) { store.deleteFolder(item.id) }
            } label: {
                Label("删除文件夹（作品移回首页）", systemImage: "trash")
            }
        }
    }
}

struct NewWorkSheet: View {
    @EnvironmentObject private var store: ArtworkStore
    @EnvironmentObject private var pro: ProStore
    @Environment(\.dismiss) private var dismiss
    let onCreate: (Artwork) -> Void
    @State private var paywall = false

    /// The sheet last laid, to start from next time.
    @AppStorage("lastSheetSpec") private var lastSheet = Data()
    /// And the couplet last laid.
    @AppStorage("lastCouplet") private var lastCouplet = Data()
    @AppStorage("newWorkCouplet") private var couplet = false
    @State private var title = ""
    @State private var spec = SheetSpec()
    @State private var coupletSpec = CoupletSpec()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    TextField(couplet ? "对联名（可不填）" : "作品名（可不填）", text: $title)
                        .font(.system(size: 17, design: .serif))
                        .padding(.horizontal, 12)
                        .frame(height: 44)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06)))
                    Picker("纸", selection: $couplet) {
                        Text("单张").tag(false)
                        Text("对联").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 10)
                Divider()
                if couplet {
                    CoupletEditor(spec: $coupletSpec)
                } else {
                    SheetEditor(spec: $spec)
                }
            }
            .navigationTitle("铺一张纸")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("开始写") { create() }
                        .fontWeight(.semibold)
                }
            }
        }
        .onAppear {
            if let last = try? JSONDecoder().decode(SheetSpec.self, from: lastSheet) { spec = last }
            if var last = try? JSONDecoder().decode(CoupletSpec.self, from: lastCouplet) {
                // Laid before there was decoration to choose.
                if last.decor == nil { last.decor = .couplet }
                coupletSpec = last
            }
        }
        .sheet(isPresented: $paywall) { PaywallView(reason: .decor) }
    }

    private func create() {
        let name = title.trimmingCharacters(in: .whitespaces)
        let work: Artwork
        if (couplet ? coupletSpec.decor : spec.decor)?.needsPro == true, !pro.isPro {
            paywall = true
            return
        }
        if couplet {
            if let data = try? JSONEncoder().encode(coupletSpec) { lastCouplet = data }
            work = store.createCouplet(title: name.isEmpty ? String(localized: "对联 \(store.ownCount + 1)") : name, spec: coupletSpec)
            // Blank sheets have no pictures of their own yet: the gallery shows them decorated.
            for sheet in store.members(of: work) {
                if let image = SheetPictures.preview.picture(SheetSpec(sheet), decor: coupletSpec.decor, diamond: coupletSpec.single,
                                                             longSide: 900) {
                    store.saveThumbnail(image, for: sheet)
                }
            }
        } else {
            if let data = try? JSONEncoder().encode(spec) { lastSheet = data }
            work = store.create(title: name.isEmpty ? String(localized: "未命名 \(store.ownCount + 1)") : name, spec: spec)
        }
        onCreate(work)
    }
}

private extension View {
    /// The bar over the gallery has no fill of its own, so the wood runs up under the title.
    /// Where the system can, sheets scrolling up under it soften into a progressive blur
    /// instead of running sharp into the title and buttons.
    @ViewBuilder
    func galleryBarEdge() -> some View {
        if #available(iOS 26, *) {
            scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            toolbarBackground(.hidden, for: .navigationBar)
        }
    }
}

/// A couplet's three sheets as they hang, for its card in the gallery.
struct CoupletThumbnail: View {
    @EnvironmentObject private var store: ArtworkStore
    let sheets: [Artwork]
    let spec: CoupletSpec

    var body: some View {
        if spec.single { doufang } else { hung }
    }

    /// A 斗方: its picture is the diamond already, the corners clear.
    private var doufang: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                ZStack {
                    Color.black.opacity(0.12)
                    if let work = sheets.first, let image = store.thumbnail(for: work) {
                        // Thumbnails are kept without transparency: the diamond is cut out again here.
                        Image(uiImage: image).resizable().clipShape(PaperOutline(diamond: true)).padding(8)
                    }
                }
            }
    }

    @ViewBuilder
    private var hung: some View {
        let banner = sheets.first { $0.couplet?.role == .banner }
        let line = sheets.first { $0.couplet?.role != .banner }
        let hanging = CoupletHanging(
            banner: CGSize(width: banner?.widthCM ?? spec.sheet(.banner).widthCM, height: banner?.heightCM ?? spec.sheet(.banner).heightCM),
            line: CGSize(width: line?.widthCM ?? spec.sheet(.upper).widthCM, height: line?.heightCM ?? spec.sheet(.upper).heightCM),
            rightToLeft: spec.rightToLeft)
        // A little room round the hanging, in the paper's own scale.
        let pad = hanging.size.width * 0.035
        Color.clear
            .aspectRatio((hanging.size.width + 2 * pad) / (hanging.size.height + 2 * pad), contentMode: .fit)
            .overlay {
                GeometryReader { geo in
                    let k = geo.size.width / (hanging.size.width + 2 * pad)
                    ZStack(alignment: .topLeading) {
                        Color.black.opacity(0.12)
                        ForEach(hanging.places, id: \.role) { place in
                            let work = sheets.first { $0.couplet?.role == place.role }
                            Group {
                                if let work, let image = store.thumbnail(for: work) {
                                    Image(uiImage: image).resizable()
                                } else {
                                    PaperKind.find(spec.paperID).tint.color
                                }
                            }
                            .frame(width: place.rect.width * k, height: place.rect.height * k)
                            .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
                            .offset(x: (place.rect.minX + pad) * k, y: (place.rect.minY + pad) * k)
                        }
                    }
                }
            }
    }
}

/// The back of a folder: a rounded board with a tab at the top left.
private struct FolderBack: Shape {
    /// Width of the tab as a fraction of the whole.
    var tab: CGFloat
    var tabHeight: CGFloat
    var radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = radius
        let tw = rect.width * tab
        let top = rect.minY + tabHeight
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY + r))
        p.addQuadCurve(to: CGPoint(x: rect.minX + r, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + tw - r, y: rect.minY))
        // The tab slopes down to the board's top edge.
        p.addCurve(to: CGPoint(x: rect.minX + tw + tabHeight, y: top),
                   control1: CGPoint(x: rect.minX + tw, y: rect.minY),
                   control2: CGPoint(x: rect.minX + tw + tabHeight * 0.4, y: top))
        p.addLine(to: CGPoint(x: rect.maxX - r, y: top))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: top + r), control: CGPoint(x: rect.maxX, y: top))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - r, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - r), control: CGPoint(x: rect.minX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

/// Lays the gallery's cards out as a captioned grid or as a waterfall. Both are the same layout
/// with a different rule, so switching between them moves each card rather than replacing it.
private struct GalleryLayout: Layout {
    var waterfall: Bool
    /// Two columns on an iPhone, however narrow that makes them.
    var phone = false

    private func frames(width: CGFloat, subviews: Subviews) -> (frames: [CGRect], height: CGFloat) {
        let gap: CGFloat = waterfall ? 12 : (phone ? 16 : 34)
        let rowGap: CGFloat = waterfall ? 12 : (phone ? 22 : 38)
        let count = phone ? 2 : max(1, Int((width + gap) / (230 + gap)))
        let column = (width - CGFloat(count - 1) * gap) / CGFloat(count)
        // A card never grows past this, however wide the column.
        let card = min(column, 320)
        var frames: [CGRect] = []
        func x(_ col: Int) -> CGFloat { CGFloat(col) * (column + gap) + (column - card) / 2 }

        if waterfall {
            // Each card goes on the shortest column so far.
            var bottoms = Array(repeating: CGFloat(0), count: count)
            for view in subviews {
                let col = bottoms.indices.min { bottoms[$0] < bottoms[$1] } ?? 0
                let h = view.sizeThatFits(ProposedViewSize(width: card, height: nil)).height
                frames.append(CGRect(x: x(col), y: bottoms[col], width: card, height: h))
                bottoms[col] += h + rowGap
            }
            return (frames, max(0, (bottoms.max() ?? 0) - rowGap))
        }
        var y: CGFloat = 0
        var index = 0
        while index < subviews.count {
            let row = Array(index..<min(subviews.count, index + count))
            let heights = row.map { subviews[$0].sizeThatFits(ProposedViewSize(width: card, height: nil)).height }
            for (col, h) in heights.enumerated() {
                frames.append(CGRect(x: x(col), y: y, width: card, height: h))
            }
            y += (heights.max() ?? 0) + rowGap
            index += count
        }
        return (frames, max(0, y - rowGap))
    }

    struct Cache {
        var width: CGFloat = -1
        var count: Int = -1
        var waterfall: Bool = false
        var phone: Bool = false
        var frames: [CGRect] = []
        var height: CGFloat = 0
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    private func resolved(width: CGFloat, subviews: Subviews, cache: inout Cache) -> (frames: [CGRect], height: CGFloat) {
        if abs(cache.width - width) < 0.5, cache.count == subviews.count,
           cache.waterfall == waterfall, cache.phone == phone {
            return (cache.frames, cache.height)
        }
        let computed = frames(width: width, subviews: subviews)
        cache = Cache(width: width, count: subviews.count, waterfall: waterfall, phone: phone,
                      frames: computed.frames, height: computed.height)
        return computed
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? 800
        return CGSize(width: width, height: resolved(width: width, subviews: subviews, cache: &cache).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let placed = resolved(width: bounds.width, subviews: subviews, cache: &cache).frames
        for (view, frame) in zip(subviews, placed) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                       proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }
}

/// On the corner of a sample work that came with the app: it does not count towards the free
/// plan's works.
private struct SampleMark: View {
    var body: some View {
        Text("示例")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .frame(height: 20)
            .background(Capsule().fill(.black.opacity(0.45)))
            .padding(7)
            .accessibilityLabel("示例作品")
    }
}

/// Over a sample whose ink is still being written from its recording.
private struct PreparingVeil: View {
    let progress: Double

    var body: some View {
        ZStack {
            Rectangle().fill(.white.opacity(0.55))
            VStack(spacing: 8) {
                ZStack {
                    Circle().stroke(.black.opacity(0.12), lineWidth: 3)
                    Circle()
                        .trim(from: 0, to: max(0.03, progress))
                        .stroke(.black.opacity(0.6), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.3), value: progress)
                }
                .frame(width: 26, height: 26)
                Text("铺墨中")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.black.opacity(0.6))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .transition(.opacity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在准备，暂时不能打开")
    }
}
