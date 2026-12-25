import SwiftUI

/// File-backed library of works: `Documents/works/<id>/{meta.json, ink.bin, fine.bin, strokes.bin, thumb.jpg}`.
@MainActor
final class ArtworkStore: ObservableObject {
    @Published private(set) var works: [Artwork] = []
    @Published private(set) var folders: [WorkFolder] = []
    /// 常用纸样, oldest first.
    @Published private(set) var presets: [SheetPreset] = []
    /// Freshly rendered thumbnails, so the gallery does not wait for the file to land.
    @Published private(set) var thumbnails: [UUID: UIImage] = [:]
    /// Works whose ink is still being written from their recording, and how far along each is.
    /// They cannot be opened until it is done.
    @Published private(set) var preparing: [UUID: Double] = [:]

    /// Where syncing with iCloud stands, for the gallery to show.
    @Published private(set) var cloudState = CloudSync.State.off
    /// The work open on the desk: syncing leaves it alone until it is closed.
    var editing: UUID? {
        didSet { if editing != oldValue { sync() } }
    }

    private let root: URL
    private let cloud: CloudSync
    private var memoryWarningObserver: NSObjectProtocol?

    private struct PendingInk {
        var seq: UInt64
        var raw: Data
        var fine: Data?
        var recording: InkRecording?
    }
    private var saveSeq: UInt64 = 0
    /// Latest ink payload still compressing on disk, so switching couplet sheets or sharing
    /// immediately after writing reads fresh ink instead of stale or missing files.
    private var pendingInk: [UUID: PendingInk] = [:]
    private var saveChain: [UUID: Task<Void, Never>] = [:]

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        root = docs.appendingPathComponent("works", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        cloud = CloudSync(local: root)
        addSamplesOnce()
        load()
        prepareInk()
        cloud.onState = { [weak self] state in self?.cloudState = state }
        cloud.onLocalChange = { [weak self] foldersReady in self?.reload(foldersReady: foldersReady) }
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.loaded.removeAll()
            }
        }
        setCloud(ProStore.cloudWanted)
    }

    private var cloudOn = false

    /// Turns syncing with iCloud on or off. It is off unless a Pro user has asked for it.
    func setCloud(_ on: Bool) {
        guard on != cloudOn else { return }
        cloudOn = on
        if on { cloud.start() } else { cloud.stop() }
    }

    // MARK: Samples and the free plan

    /// The ids of the sample works that come with the app. They stay samples however they are
    /// edited, and do not count towards the free plan's works; a copy of one is a work like any other.
    static let sampleIDs: Set<UUID> = {
        guard let samples = Bundle.main.url(forResource: "SampleWorks", withExtension: nil) else { return [] }
        let dirs = (try? FileManager.default.contentsOfDirectory(at: samples, includingPropertiesForKeys: nil)) ?? []
        return Set(dirs.compactMap { dir in
            (try? Data(contentsOf: dir.appendingPathComponent("meta.json")))
                .flatMap { try? JSONDecoder().decode(Artwork.self, from: $0) }?.id
        })
    }()

    func isSample(_ work: Artwork) -> Bool { Self.sampleIDs.contains(work.id) }

    /// The folder in the app a sample work came from.
    private func sampleSource(_ id: UUID) -> URL? {
        guard let samples = Bundle.main.url(forResource: "SampleWorks", withExtension: nil) else { return nil }
        let dirs = (try? FileManager.default.contentsOfDirectory(at: samples, includingPropertiesForKeys: nil)) ?? []
        return dirs.first { dir in
            (try? Data(contentsOf: dir.appendingPathComponent("meta.json")))
                .flatMap { try? JSONDecoder().decode(Artwork.self, from: $0) }?.id == id
        }
    }

    /// Puts a sample work back as it came with the app: its writing, paper, size, guides,
    /// decoration and effects; whatever was written or changed on it since is gone. It stays in
    /// the folder it was filed in. Its ink is written again from the recording, as the first time,
    /// and the work comes back as it is now; nil if it is not a sample.
    func resetSample(_ work: Artwork) async -> Artwork? {
        guard let source = sampleSource(work.id),
              let data = try? Data(contentsOf: source.appendingPathComponent("meta.json")),
              var fresh = try? JSONDecoder().decode(Artwork.self, from: data) else { return nil }
        pendingInk[work.id] = nil
        saveChain[work.id]?.cancel()
        saveChain[work.id] = nil
        let fm = FileManager.default
        let here = dir(work.id)
        try? fm.createDirectory(at: here, withIntermediateDirectories: true)
        // Everything of its own goes (ink, its detail, a copybook), and the sample's files come back.
        for file in (try? fm.contentsOfDirectory(at: here, includingPropertiesForKeys: nil)) ?? [] {
            try? fm.removeItem(at: file)
        }
        for file in (try? fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)) ?? [] {
            try? fm.copyItem(at: file, to: here.appendingPathComponent(file.lastPathComponent))
        }
        fresh.folderID = work.folderID
        thumbnails[work.id] = nil
        loaded[work.id] = nil
        update(fresh)
        preparing[work.id] = 0
        await rebuildInk(for: fresh)
        preparing[work.id] = nil
        // New ink, for syncing to send on to the other devices.
        inkLanded(work.id)
        return works.first { $0.id == work.id }
    }

    /// How many works count towards the free plan's limit: all but the samples. A couplet's
    /// three sheets are one work.
    var ownCount: Int { works.reduce(0) { $0 + (isSample($1) || !isLead($1) ? 0 : 1) } }

    // MARK: 对联

    /// The sheets of the couplet `work` belongs to, 上联, 下联, 横批; just the work if it is not one.
    func members(of work: Artwork) -> [Artwork] {
        guard let set = work.couplet?.setID else { return [work] }
        return works.filter { $0.couplet?.setID == set }.sorted { ($0.couplet?.role.order ?? 0) < ($1.couplet?.role.order ?? 0) }
    }

    /// The sheet that stands for its couplet in the gallery: 上联, or whichever is left.
    func isLead(_ work: Artwork) -> Bool {
        guard work.couplet != nil else { return true }
        return members(of: work).first?.id == work.id
    }

    /// Every sheet of every couplet among `ids`.
    private func withMembers(_ ids: Set<UUID>) -> Set<UUID> {
        let sets = Set(works.filter { ids.contains($0.id) }.compactMap { $0.couplet?.setID })
        return ids.union(works.filter { $0.couplet.map { sets.contains($0.setID) } ?? false }.map(\.id))
    }

    /// The works shown in a folder (or on the top level): one card for each couplet, placed by
    /// the last change to any of its sheets.
    func shown(in folder: UUID?) -> [Artwork] {
        let here = works(in: folder)
        var latest: [UUID: Date] = [:]
        for work in here { if let set = work.couplet?.setID { latest[set] = max(latest[set] ?? .distantPast, work.updatedAt) } }
        return here.filter(isLead).sorted {
            let a = $0.couplet.flatMap { latest[$0.setID] } ?? $0.updatedAt
            let b = $1.couplet.flatMap { latest[$0.setID] } ?? $1.updatedAt
            return a > b
        }
    }

    /// Lays the three sheets of a new couplet. Returns 上联, the one to write first.
    @discardableResult
    func createCouplet(title: String, spec: CoupletSpec) -> Artwork {
        let set = UUID()
        var made: [Artwork] = []
        // 横批 first, so 上联 ends up on top of the list.
        for role in [CoupletRole.banner, .lower, .upper] where spec.roles.contains(role) {
            let sheet = spec.sheet(role)
            var work = Artwork(title: title, paperID: sheet.paperID, widthCM: sheet.widthCM, heightCM: sheet.heightCM, guide: sheet.guide)
            work.couplet = CoupletPart(setID: set, role: role, spec: spec)
            try? FileManager.default.createDirectory(at: dir(work.id), withIntermediateDirectories: true)
            writeMeta(work)
            works.insert(work, at: 0)
            made.append(work)
        }
        sync()
        return made.last!
    }

    /// The samples the first versions came with. An app that added its samples before each was
    /// kept track of by name has offered these, and no others.
    private static let firstSamples = ["bamboo", "fu", "furuike", "goyo", "jingyesi", "mountains", "plum", "qianziwen", "still-water", "yong"]

    /// The sample works that come with the app are put in the library once each, ink, recording
    /// and all: the first time the app opens, and a new one the first time a version that has it
    /// does. They keep the ids they were baked with, so a second device does not add them twice,
    /// and their dates are old, so deleting or editing one anywhere wins.
    private func addSamplesOnce() {
        let defaults = UserDefaults.standard
        var offered = Set(defaults.stringArray(forKey: "samplesOffered") ?? (defaults.bool(forKey: "samplesAdded") ? Self.firstSamples : []))
        guard let samples = Bundle.main.url(forResource: "SampleWorks", withExtension: nil) else { return }
        let fm = FileManager.default
        let fresh = ((try? fm.contentsOfDirectory(at: samples, includingPropertiesForKeys: nil)) ?? [])
            .filter { !offered.contains($0.lastPathComponent) }
        guard !fresh.isEmpty else { return }
        offered.formUnion(fresh.map(\.lastPathComponent))
        defaults.set(offered.sorted(), forKey: "samplesOffered")
        defaults.set(true, forKey: "samplesAdded")
        let gone = cloud.withLocalLock {
            (try? JSONDecoder().decode([String: Date].self, from: Data(contentsOf: goneURL))) ?? [:]
        }
        for source in fresh {
            guard let data = try? Data(contentsOf: source.appendingPathComponent("meta.json")),
                  let work = try? JSONDecoder().decode(Artwork.self, from: data),
                  gone[work.id.uuidString] == nil, !fm.fileExists(atPath: dir(work.id).path) else { continue }
            try? fm.copyItem(at: source, to: dir(work.id))
        }
    }

    /// Compares the library with iCloud soon. Called after every change, and when the app
    /// comes to the front. Holds all sheets of an active couplet and any in-flight saves.
    func sync() {
        var hold = Set(pendingInk.keys)
        if let editing { hold.insert(editing) }
        cloud.kick(holding: withMembers(hold))
    }

    /// Reads the library again after syncing replaced or removed works on disk.
    private func reload(foldersReady: Bool = true) {
        loaded = [:]
        let heldIDs = withMembers((editing.map { Set([$0]) } ?? []).union(pendingInk.keys))
        // Keep in-memory thumbnails only for works currently open or saving.
        thumbnails = thumbnails.filter { heldIDs.contains($0.key) }
        load(pruneOrphanFolders: foldersReady)
        prepareInk()
    }

    private var goneURL: URL { root.appendingPathComponent("deleted.json") }

    /// Notes a deletion, so syncing removes the thing elsewhere instead of bringing it back.
    private func noteDeleted(_ id: UUID) {
        cloud.withLocalLock {
            var gone = (try? JSONDecoder().decode([String: Date].self, from: Data(contentsOf: goneURL))) ?? [:]
            gone[id.uuidString] = Date()
            if let data = try? JSONEncoder().encode(gone) { try? data.write(to: goneURL, options: .atomic) }
        }
    }

    private func dir(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    func thumbURL(_ id: UUID) -> URL { dir(id).appendingPathComponent("thumb.jpg") }
    private func inkURL(_ id: UUID) -> URL { dir(id).appendingPathComponent("ink.bin") }
    private func fineURL(_ id: UUID) -> URL { dir(id).appendingPathComponent("fine.bin") }
    private func strokesURL(_ id: UUID) -> URL { dir(id).appendingPathComponent("strokes.bin") }
    private func copybookURL(_ id: UUID) -> URL { dir(id).appendingPathComponent(CloudSync.copybookFile) }
    private var foldersURL: URL { root.appendingPathComponent("folders.json") }
    private var presetsURL: URL { root.appendingPathComponent("presets.json") }
    private func metaURL(_ id: UUID) -> URL { dir(id).appendingPathComponent("meta.json") }

    /// Thumbnails read from disk, kept so that a view asking twice gets the very same image:
    /// a new one each time makes SwiftUI fade between them whenever the gallery animates.
    private var loaded: [UUID: UIImage] = [:]

    func thumbnail(for work: Artwork) -> UIImage? {
        if let fresh = thumbnails[work.id] { return fresh }
        if let kept = loaded[work.id] { return kept }
        let image = UIImage(contentsOfFile: thumbURL(work.id).path)
        loaded[work.id] = image
        return image
    }

    private func load(pruneOrphanFolders: Bool = true) {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        works = dirs.compactMap { url in
            guard let data = try? Data(contentsOf: url.appendingPathComponent("meta.json")) else { return nil }
            return try? decoder.decode(Artwork.self, from: data)
        }
        .sorted { $0.updatedAt > $1.updatedAt }
        cloud.withLocalLock {
            if let data = try? Data(contentsOf: foldersURL), let saved = try? decoder.decode([WorkFolder].self, from: data) {
                folders = saved
            }
            presets = (try? Data(contentsOf: presetsURL)).flatMap { try? decoder.decode([SheetPreset].self, from: $0) } ?? []
        }
        // Only strip unknown folder IDs once `folders.json` is known to be present locally.
        guard pruneOrphanFolders else { return }
        let known = Set(folders.map(\.id))
        for i in works.indices where works[i].folderID.map({ !known.contains($0) }) == true {
            works[i].folderID = nil
            works[i].changedAt = Date()
            writeMeta(works[i])
        }
    }

    // MARK: 常用纸样

    private func writePresets() {
        cloud.withLocalLock {
            if let data = try? JSONEncoder().encode(presets) {
                try? data.write(to: presetsURL, options: .atomic)
            }
        }
        sync()
    }

    @discardableResult
    func savePreset(name: String, spec: SheetSpec) -> SheetPreset {
        let preset = SheetPreset(name: name, spec: spec)
        presets.append(preset)
        writePresets()
        return preset
    }

    func renamePreset(_ id: UUID, to name: String) {
        guard let i = presets.firstIndex(where: { $0.id == id }) else { return }
        presets[i].name = name
        presets[i].changedAt = Date()
        writePresets()
    }

    func deletePreset(_ id: UUID) {
        presets.removeAll { $0.id == id }
        noteDeleted(id)
        writePresets()
    }

    // MARK: Folders

    private func writeFolders() {
        cloud.withLocalLock {
            if let data = try? JSONEncoder().encode(folders) {
                try? data.write(to: foldersURL, options: .atomic)
            }
        }
        sync()
    }

    func works(in folder: UUID?) -> [Artwork] { works.filter { $0.folderID == folder } }

    @discardableResult
    func createFolder(name: String) -> WorkFolder {
        let folder = WorkFolder(name: name)
        folders.append(folder)
        writeFolders()
        return folder
    }

    func renameFolder(_ id: UUID, to name: String) {
        guard let i = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[i].name = name
        folders[i].changedAt = Date()
        writeFolders()
    }

    /// Removes the folder only; what was in it goes back to the top level.
    func deleteFolder(_ id: UUID) {
        move(Set(works(in: id).map(\.id)), to: nil)
        folders.removeAll { $0.id == id }
        noteDeleted(id)
        writeFolders()
    }

    func move(_ ids: Set<UUID>, to folder: UUID?) {
        let ids = withMembers(ids)
        for i in works.indices where ids.contains(works[i].id) && works[i].folderID != folder {
            works[i].folderID = folder
            works[i].changedAt = Date()
            writeMeta(works[i])
        }
        sync()
    }

    func delete(_ ids: Set<UUID>) {
        let ids = withMembers(ids)
        for work in works where ids.contains(work.id) { deleteOne(work) }
    }

    @discardableResult
    func create(title: String, spec: SheetSpec) -> Artwork {
        create(title: title, paperID: spec.paperID, size: PaperSize(name: "", widthCM: spec.widthCM, heightCM: spec.heightCM),
               guide: spec.guide, decor: spec.decor)
    }

    func create(title: String, paperID: String, size: PaperSize, guide: GuideConfig, decor: Decor? = nil) -> Artwork {
        var work = Artwork(title: title, paperID: paperID, widthCM: size.widthCM, heightCM: size.heightCM, guide: guide)
        work.decor = decor?.isEmpty == true ? nil : decor
        try? FileManager.default.createDirectory(at: dir(work.id), withIntermediateDirectories: true)
        writeMeta(work)
        works.insert(work, at: 0)
        sync()
        return work
    }

    /// A second copy of a work, ink and all, filed next to the original. A couplet is copied
    /// whole, as a couplet of its own; its 上联 is returned.
    @discardableResult
    func duplicate(_ work: Artwork) -> Artwork {
        let set = work.couplet != nil ? UUID() : nil
        let title = work.title + " " + String(localized: "副本")
        var lead: Artwork?
        for member in members(of: work).reversed() {
            let copy = duplicateOne(member, title: title, set: set)
            if lead == nil || member.id == work.id || copy.couplet?.role == .upper { lead = copy }
        }
        return lead!
    }

    private func duplicateOne(_ work: Artwork, title: String, set: UUID?) -> Artwork {
        var copy = work
        copy.id = UUID()
        copy.title = title
        copy.createdAt = Date()
        copy.updatedAt = Date()
        if let set { copy.couplet?.setID = set }
        // Everything the work has on disk goes along; the record is then written over.
        do {
            try FileManager.default.copyItem(at: dir(work.id), to: dir(copy.id))
        } catch {
            try? FileManager.default.createDirectory(at: dir(copy.id), withIntermediateDirectories: true)
        }
        // A thumbnail or ink payload still on its way to disk exists only in memory.
        if let fresh = thumbnails[work.id] { thumbnails[copy.id] = fresh }
        update(copy)
        if let pending = pendingInk[work.id] {
            saveInk(pending.raw, fine: pending.fine, recording: pending.recording, thumbnail: thumbnails[copy.id], for: copy)
        }
        return copy
    }

    func update(_ work: Artwork) {
        var work = work
        work.changedAt = Date()
        let known = works.firstIndex { $0.id == work.id }
        // The ink's revision is the store's to set: a caller's older copy must not put it back.
        if let known { work.inkRev = works[known].inkRev }
        writeMeta(work)
        defer { sync() }
        if let i = known {
            works[i] = work
        } else {
            works.insert(work, at: 0)
        }
        works.sort { $0.updatedAt > $1.updatedAt }
        // A couplet's sheets share their name and folder.
        if let set = work.couplet?.setID {
            for i in works.indices where works[i].couplet?.setID == set && works[i].id != work.id
                && (works[i].title != work.title || works[i].folderID != work.folderID) {
                works[i].title = work.title
                works[i].folderID = work.folderID
                works[i].changedAt = Date()
                writeMeta(works[i])
            }
        }
    }

    /// Deletes the work, and with a couplet the other two sheets as well.
    func delete(_ work: Artwork) {
        for member in members(of: work) { deleteOne(member) }
    }

    private func deleteOne(_ work: Artwork) {
        pendingInk[work.id] = nil
        saveChain[work.id]?.cancel()
        saveChain[work.id] = nil
        try? FileManager.default.removeItem(at: dir(work.id))
        noteDeleted(work.id)
        defer { sync() }
        works.removeAll { $0.id == work.id }
        thumbnails[work.id] = nil
        loaded[work.id] = nil
    }

    private func writeMeta(_ work: Artwork) {
        try? FileManager.default.createDirectory(at: dir(work.id), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(work) {
            try? data.write(to: metaURL(work.id), options: .atomic)
        }
    }

    /// Raw RGBA16F ink layer (absorbance), LZFSE-compressed on disk.
    /// `fine` is the display-resolution detail layer (see `PaperRenderer.fineData`).
    /// `recording` is how the ink was written (see `InkRecording`); nil removes any older one.
    func saveInk(_ raw: Data, fine: Data?, recording: InkRecording?, thumbnail: UIImage?, for work: Artwork) {
        let id = work.id
        saveSeq &+= 1
        let seq = saveSeq
        pendingInk[id] = PendingInk(seq: seq, raw: raw, fine: fine, recording: recording)

        var work = work
        work.updatedAt = Date()
        work.replayable = recording?.isReplayable ?? false
        update(work)
        if let i = works.firstIndex(where: { $0.id == id }), works[i].replayable != work.replayable {
            works[i].replayable = work.replayable
            writeMeta(works[i])
        }
        if let thumbnail { thumbnails[id] = thumbnail }
        let workDir = dir(id), metaURL = metaURL(id), inkURL = inkURL(id), thumbURL = thumbURL(id), fineURL = fineURL(id)
        let strokesURL = strokesURL(id)
        let previous = saveChain[id]
        saveChain[id] = Task.detached(priority: .utility) { [weak self] in
            _ = await previous?.value
            let stillLatest = await MainActor.run { [weak self] in self?.pendingInk[id]?.seq == seq }
            guard stillLatest, FileManager.default.fileExists(atPath: metaURL.path) else { return }
            try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
            if let packed = recording?.encoded() {
                try? packed.write(to: strokesURL, options: .atomic)
            } else {
                try? FileManager.default.removeItem(at: strokesURL)
            }
            if let packed = try? (raw as NSData).compressed(using: .lzfse) {
                try? (packed as Data).write(to: inkURL, options: .atomic)
            }
            if let fine, let packed = try? (fine as NSData).compressed(using: .lzfse) {
                try? (packed as Data).write(to: fineURL, options: .atomic)
            } else if fine == nil {
                try? FileManager.default.removeItem(at: fineURL)
            }
            if let jpg = thumbnail?.jpegData(compressionQuality: 0.85) {
                try? jpg.write(to: thumbURL, options: .atomic)
            }
            await MainActor.run { [weak self] in
                guard let self, self.pendingInk[id]?.seq == seq else { return }
                self.pendingInk[id] = nil
                self.saveChain[id] = nil
                self.inkLanded(id)
            }
        }
    }

    /// A new picture of a work whose ink has not changed (snow has settled on it since).
    func saveThumbnail(_ thumbnail: UIImage, for work: Artwork) {
        let id = work.id
        thumbnails[id] = thumbnail
        let url = thumbURL(id), metaURL = metaURL(id)
        Task.detached(priority: .utility) { [weak self] in
            guard FileManager.default.fileExists(atPath: metaURL.path),
                  let jpg = thumbnail.jpegData(compressionQuality: 0.85) else { return }
            try? jpg.write(to: url, options: .atomic)
            await MainActor.run { [weak self] in
                guard let self, let i = self.works.firstIndex(where: { $0.id == id }) else { return }
                self.works[i].changedAt = Date()
                self.writeMeta(self.works[i])
                self.sync()
            }
        }
    }

    /// The ink files are on disk: only now is the work marked as having new ink, so syncing
    /// never sends a record that is ahead of its files.
    private func inkLanded(_ id: UUID) {
        guard let i = works.firstIndex(where: { $0.id == id }) else { return }
        works[i].inkRev = UUID().uuidString
        works[i].changedAt = Date()
        writeMeta(works[i])
        sync()
    }

    // MARK: Copybook

    /// 字帖: the picture a work is written over, kept as the image file it is; nil takes it away.
    func saveCopybook(_ picture: Data?, for work: Artwork) {
        let url = copybookURL(work.id)
        if let picture {
            try? FileManager.default.createDirectory(at: dir(work.id), withIntermediateDirectories: true)
            try? picture.write(to: url, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func loadCopybook(for work: Artwork) -> UIImage? {
        guard work.copybook != nil, let data = try? Data(contentsOf: copybookURL(work.id)) else { return nil }
        return UIImage(data: data)
    }

    func loadInk(for work: Artwork) -> Data? {
        if let pending = pendingInk[work.id], pending.raw.count == work.inkWidth * work.inkHeight * 8 {
            return pending.raw
        }
        guard let packed = try? Data(contentsOf: inkURL(work.id)),
              let raw = try? (packed as NSData).decompressed(using: .lzfse) as Data,
              raw.count == work.inkWidth * work.inkHeight * 8 else { return nil }
        return raw
    }

    /// How the work's ink was written, if that was recorded.
    func loadRecording(for work: Artwork) -> InkRecording? {
        if let pending = pendingInk[work.id] { return pending.recording }
        guard let data = try? Data(contentsOf: strokesURL(work.id)) else { return nil }
        return InkRecording.decode(data)
    }

    /// The ink is not on disk but the recording can write it again. The sample works come with
    /// their recordings only, and get their ink this way.
    private func needsInkRebuild(_ work: Artwork) -> Bool {
        pendingInk[work.id] == nil && preparing[work.id] == nil
            && !FileManager.default.fileExists(atPath: inkURL(work.id).path)
            && (loadRecording(for: work)?.isReplayable ?? false)
    }

    /// Writes the ink of every work that has a recording but no ink yet, newest first, one at a
    /// time. Until its ink is down a work is listed in `preparing` and cannot be opened.
    private func prepareInk() {
        let waiting = works.filter(needsInkRebuild)
        guard !waiting.isEmpty else { return }
        for work in waiting { preparing[work.id] = 0 }
        Task {
            for work in waiting {
                await rebuildInk(for: work)
                preparing[work.id] = nil
            }
        }
    }

    /// Plays the work's recording onto a blank sheet off screen and keeps the ink it writes.
    /// Only the ink files are written: the record, its dates and `inkRev` stay as they were, so
    /// there is nothing new to sync, and every device writes its own.
    private func rebuildInk(for work: Artwork) async {
        guard let recording = loadRecording(for: work), recording.isReplayable else { return }
        let id = work.id, inkURL = inkURL(id), fineURL = fineURL(id), metaURL = metaURL(id)
        let paper = work.paper, guide = work.guide, widthCM = work.widthCM, heightCM = work.heightCM
        // The display layer as fine as this screen shows the sheet at life size.
        let size = simulationSize(widthCM: widthCM, heightCM: heightCM)
        let detail = Float(132.0 * Double(UIScreen.main.nativeScale) / 2.54 / size.pxPerCM)
        await Task.detached(priority: .userInitiated) { [weak self] in
            let result = InkRebuild.run(recording, paper: paper, guide: guide, widthCM: widthCM, heightCM: heightCM,
                                        detail: detail) { p in
                Task { @MainActor [weak self] in
                    if self?.preparing[id] != nil { self?.preparing[id] = p }
                }
            }
            // Deleted meanwhile: leave no stray files behind.
            guard let result, FileManager.default.fileExists(atPath: metaURL.path) else { return }
            // The ink goes last: its being there is what says the work has its ink.
            if let fine = result.fine, let packed = try? (fine as NSData).compressed(using: .lzfse) {
                try? (packed as Data).write(to: fineURL, options: .atomic)
            }
            if let packed = try? (result.ink as NSData).compressed(using: .lzfse) {
                try? (packed as Data).write(to: inkURL, options: .atomic)
            }
        }.value
    }

    func loadFine(for work: Artwork) -> Data? {
        if let pending = pendingInk[work.id] { return pending.fine }
        guard let packed = try? Data(contentsOf: fineURL(work.id)) else { return nil }
        return try? (packed as NSData).decompressed(using: .lzfse) as Data
    }
}
