import CryptoKit
import SwiftUI

func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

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
    /// Non-nil when the most recent disk write failed (e.g. out of storage space).
    @Published var lastSaveError: String?
    /// The work open on the desk: syncing leaves it alone until it is closed.
    var editing: UUID? {
        didSet { if editing != oldValue { sync() } }
    }

    private let root: URL
    private let cloud: CloudSync
    private var memoryWarningObserver: NSObjectProtocol?
    private var activeObserver: NSObjectProtocol?
    private var preparingInk = false

    private struct PendingInk {
        var seq: UInt64
        var writeToken: UInt64
        var raw: Data
        var fine: Data?
        var recording: InkRecording?
    }
    private var saveSeq: UInt64 = 0
    /// Latest ink payload still compressing on disk, so switching couplet sheets or sharing
    /// immediately after writing reads fresh ink instead of stale or missing files.
    private var pendingInk: [UUID: PendingInk] = [:]
    private var saveChain: [UUID: Task<Void, Never>] = [:]

    var hasUnsavedInk: Set<UUID> { Set(pendingInk.keys) }

    /// Tries again to write the ink whose last save failed (the disk was full, say): it is
    /// still held here. Called when the app comes back to the front, and before a pass of syncing.
    func retryFailedSaves() {
        for (id, pending) in pendingInk where saveChain[id] == nil {
            guard let work = works.first(where: { $0.id == id }) else { continue }
            saveInk(pending.raw, fine: pending.fine, recording: pending.recording, thumbnail: thumbnails[id], for: work)
        }
    }

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        root = docs.appendingPathComponent("works", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        cloud = CloudSync(local: root)
        addSamplesOnce()
        load()
        // On a first launch the samples' ink is written by playing their recordings on the GPU,
        // which the welcome's own drawing would stutter under: that waits until it is over.
        if !OnboardingView.wanted { prepareInk() }
        cloud.onState = { [weak self] state in self?.cloudState = state }
        cloud.onLocalChange = { [weak self] in self?.reload() }
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.loaded.removeAll()
            }
        }
        activeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.retryFailedSaves()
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
        let id = work.id
        saveSeq &+= 1
        let resetToken = cloud.beginWriting(id)
        if let old = pendingInk.removeValue(forKey: id) {
            cloud.endWriting(id, token: old.writeToken)
        }
        defer {
            cloud.endWriting(id, token: resetToken)
            sync()
        }
        if let inflight = saveChain[id] {
            inflight.cancel()
            _ = await inflight.value
            saveChain[id] = nil
        }
        let fm = FileManager.default
        let here = dir(id)
        try? fm.createDirectory(at: here, withIntermediateDirectories: true)
        // Everything of its own goes (ink, its detail, a copybook), and the sample's files come back.
        for file in (try? fm.contentsOfDirectory(at: here, includingPropertiesForKeys: nil)) ?? [] {
            try? fm.removeItem(at: file)
        }
        for file in (try? fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)) ?? [] {
            try? fm.copyItem(at: file, to: here.appendingPathComponent(file.lastPathComponent))
        }
        fresh.folderID = work.folderID
        thumbnails[id] = nil
        loaded[id] = nil
        update(fresh)
        preparing[id] = 0
        await rebuildInk(for: fresh)
        preparing[id] = nil
        // New ink, for syncing to send on to the other devices.
        inkLanded(id, hashes: computeWorkHashes(id))
        return works.first { $0.id == id }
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
    private func reload() {
        loaded = [:]
        let heldIDs = withMembers((editing.map { Set([$0]) } ?? []).union(pendingInk.keys))
        // Keep in-memory thumbnails only for works currently open or saving.
        thumbnails = thumbnails.filter { heldIDs.contains($0.key) }
        load()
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

    private func load() {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        works = dirs.compactMap { url in
            guard let data = try? Data(contentsOf: url.appendingPathComponent("meta.json")) else { return nil }
            return try? decoder.decode(Artwork.self, from: data)
        }
        .sorted { $0.updatedAt > $1.updatedAt }
        var gone: [String: Date] = [:]
        cloud.withLocalLock {
            if let data = try? Data(contentsOf: foldersURL), let saved = try? decoder.decode([WorkFolder].self, from: data) {
                folders = saved
            }
            presets = (try? Data(contentsOf: presetsURL)).flatMap { try? decoder.decode([SheetPreset].self, from: $0) } ?? []
            gone = (try? Data(contentsOf: goneURL)).flatMap { try? decoder.decode([String: Date].self, from: $0) } ?? [:]
        }
        // Only unbind a work's folderID when that folder has an explicit deletion tombstone in
        // `deleted.json`, so works arriving before `folders.json` (or across a cold launch while
        // `folders.json` is still downloading) never lose their folder assignment.
        let known = Set(folders.map(\.id))
        for i in works.indices {
            guard let fid = works[i].folderID, !known.contains(fid), gone[fid.uuidString] != nil else { continue }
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

    /// The works of a folder, or of the top level. A work whose folder is not known here (its
    /// list has yet to arrive from iCloud) shows on the top level meanwhile, not nowhere.
    func works(in folder: UUID?) -> [Artwork] {
        guard let folder else {
            let known = Set(folders.map(\.id))
            return works.filter { $0.folderID.map { !known.contains($0) } ?? true }
        }
        return works.filter { $0.folderID == folder }
    }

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
        // Revisions and companion-file hashes are the store's to maintain.
        if let known {
            work.inkRev = works[known].inkRev
            work.thumbRev = works[known].thumbRev
            // A caller's copy may be older than the files: `saveCopybook` and `inkLanded` keep
            // the hashes here, and a stale one would stop the work from ever being sent.
            var hashes = works[known].fileHashes
            if work.copybook == nil { hashes?.removeValue(forKey: CloudSync.copybookFile) }
            work.fileHashes = hashes
        }
        // Do not overwrite on-disk meta.json with newerink dimensions while `saveInk` is still
        // compressing to disk; `inkLanded` commits the new metadata once all files are persisted.
        let deferDiskMeta = pendingInk[work.id] != nil
        if !deferDiskMeta { writeMeta(work) }
        defer { if !deferDiskMeta { sync() } }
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
                if pendingInk[works[i].id] == nil { writeMeta(works[i]) }
            }
        }
    }

    /// Deletes the work, and with a couplet the other two sheets as well.
    func delete(_ work: Artwork) {
        for member in members(of: work) { deleteOne(member) }
    }

    private func deleteOne(_ work: Artwork) {
        saveSeq &+= 1
        if let old = pendingInk.removeValue(forKey: work.id) {
            cloud.endWriting(work.id, token: old.writeToken)
        }
        cloud.cancelWriting(work.id)
        saveChain[work.id]?.cancel()
        saveChain[work.id] = nil
        try? FileManager.default.removeItem(at: dir(work.id))
        noteDeleted(work.id)
        defer { sync() }
        works.removeAll { $0.id == work.id }
        thumbnails[work.id] = nil
        loaded[work.id] = nil
    }

    private func computeWorkHashes(_ id: UUID) -> [String: String] {
        var hashes: [String: String] = [:]
        let d = dir(id)
        for name in CloudSync.workFiles + [CloudSync.copybookFile] {
            if let data = try? Data(contentsOf: d.appendingPathComponent(name)) {
                hashes[name] = sha256Hex(data)
            }
        }
        return hashes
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
        let writeToken = cloud.beginWriting(id)
        if let old = pendingInk[id] {
            cloud.endWriting(id, token: old.writeToken)
        }
        pendingInk[id] = PendingInk(seq: seq, writeToken: writeToken, raw: raw, fine: fine, recording: recording)
        lastSaveError = nil

        var work = work
        work.updatedAt = Date()
        work.replayable = recording?.isReplayable ?? false
        // Ensure the directory exists before launching background writes without exposing
        // unpersisted ink dimensions to CloudSync ahead of the companion files.
        try? FileManager.default.createDirectory(at: dir(id), withIntermediateDirectories: true)
        update(work)
        if let i = works.firstIndex(where: { $0.id == id }) {
            works[i].replayable = work.replayable
        }
        if let thumbnail { thumbnails[id] = thumbnail }
        let workDir = dir(id), inkURL = inkURL(id), thumbURL = thumbURL(id), fineURL = fineURL(id)
        let strokesURL = strokesURL(id), copybookURL = copybookURL(id)
        let previous = saveChain[id]
        saveChain[id] = Task.detached(priority: .utility) { [weak self] in
            _ = await previous?.value
            guard !Task.isCancelled else { return }
            let stillLatest = await MainActor.run { [weak self] in self?.pendingInk[id]?.seq == seq }
            guard stillLatest else { return }

            do {
                try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
                let inkData = try (raw as NSData).compressed(using: .lzfse) as Data
                let fineData: Data? = if let fine { try (fine as NSData).compressed(using: .lzfse) as Data } else { nil }
                let strokesData: Data?
                if let recording {
                    guard let packed = recording.encoded() else {
                        throw CocoaError(.coderInvalidValue)
                    }
                    strokesData = packed
                } else {
                    strokesData = nil
                }
                let jpgData = thumbnail?.jpegData(compressionQuality: 0.85)
                guard !Task.isCancelled else { return }
                let canCommit = await MainActor.run { [weak self] in
                    guard let self else { return false }
                    return self.pendingInk[id]?.seq == seq && self.works.contains(where: { $0.id == id })
                }
                guard canCommit else { return }

                // Write to sequence-scoped staging files first so neither failed writes nor
                // cancelled tasks can half-overwrite the committed revision on disk.
                let fm = FileManager.default
                let inkTmp = workDir.appendingPathComponent(".ink.\(seq).tmp")
                let fineTmp = workDir.appendingPathComponent(".fine.\(seq).tmp")
                let strokesTmp = workDir.appendingPathComponent(".strokes.\(seq).tmp")
                let thumbTmp = workDir.appendingPathComponent(".thumb.\(seq).tmp")
                defer {
                    for u in [inkTmp, fineTmp, strokesTmp, thumbTmp] { try? fm.removeItem(at: u) }
                }
                try inkData.write(to: inkTmp, options: .atomic)
                if let fineData { try fineData.write(to: fineTmp, options: .atomic) }
                if let strokesData { try strokesData.write(to: strokesTmp, options: .atomic) }
                if let jpgData { try jpgData.write(to: thumbTmp, options: .atomic) }

                guard !Task.isCancelled else { return }
                let readyToSwap = await MainActor.run { [weak self] in
                    guard let self else { return false }
                    return self.pendingInk[id]?.seq == seq && self.works.contains(where: { $0.id == id })
                }
                guard readyToSwap else { return }

                let targets = [inkURL, fineURL, strokesURL, thumbURL]
                var backups: [(bak: URL, dst: URL)] = []
                for dst in targets where fm.fileExists(atPath: dst.path) {
                    let bak = workDir.appendingPathComponent(".\(dst.lastPathComponent).\(seq).bak")
                    try? fm.removeItem(at: bak)
                    if (try? fm.linkItem(at: dst, to: bak)) != nil || (try? fm.copyItem(at: dst, to: bak)) != nil {
                        backups.append((bak, dst))
                    }
                }
                defer {
                    for (bak, _) in backups { try? fm.removeItem(at: bak) }
                }

                let replaceAtomically = { (tmp: URL, dst: URL) throws in
                    if fm.fileExists(atPath: dst.path) {
                        _ = try fm.replaceItemAt(dst, withItemAt: tmp)
                    } else {
                        try fm.moveItem(at: tmp, to: dst)
                    }
                }
                do {
                    try replaceAtomically(inkTmp, inkURL)
                    if fineData != nil {
                        try replaceAtomically(fineTmp, fineURL)
                    } else {
                        try? fm.removeItem(at: fineURL)
                    }
                    if strokesData != nil {
                        try replaceAtomically(strokesTmp, strokesURL)
                    } else {
                        try? fm.removeItem(at: strokesURL)
                    }
                    if jpgData != nil {
                        try replaceAtomically(thumbTmp, thumbURL)
                    }
                } catch {
                    // Roll back any already-swapped files so on-disk revision stays atomic.
                    let backedUp = Set(backups.map { $0.dst.path })
                    for dst in targets where !backedUp.contains(dst.path) {
                        try? fm.removeItem(at: dst)
                    }
                    for (bak, dst) in backups {
                        try? fm.removeItem(at: dst)
                        try? fm.moveItem(at: bak, to: dst)
                    }
                    throw error
                }

                var hashes: [String: String] = ["ink.bin": sha256Hex(inkData)]
                if let fineData { hashes["fine.bin"] = sha256Hex(fineData) }
                if let strokesData { hashes["strokes.bin"] = sha256Hex(strokesData) }
                if let jpgData {
                    hashes["thumb.jpg"] = sha256Hex(jpgData)
                } else if let existingThumb = try? Data(contentsOf: thumbURL) {
                    hashes["thumb.jpg"] = sha256Hex(existingThumb)
                }
                if let copyData = try? Data(contentsOf: copybookURL) {
                    hashes[CloudSync.copybookFile] = sha256Hex(copyData)
                }
                let finalHashes = hashes
                let wroteThumb = jpgData != nil

                await MainActor.run { [weak self] in
                    guard let self, self.pendingInk[id]?.seq == seq else { return }
                    self.pendingInk[id] = nil
                    self.saveChain[id] = nil
                    self.cloud.endWriting(id, token: writeToken)
                    self.inkLanded(id, hashes: finalHashes, bumpedThumb: wroteThumb)
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, self.pendingInk[id]?.seq == seq else { return }
                    // Keep pendingInk intact so retry or export can still read the latest strokes,
                    // and do NOT advance inkRev or upload partial state to iCloud.
                    self.saveChain[id] = nil
                    self.lastSaveError = error.localizedDescription
                }
            }
        }
    }

    /// A new picture of a work whose ink has not changed (snow has settled on it since).
    func saveThumbnail(_ thumbnail: UIImage, for work: Artwork) {
        let id = work.id
        thumbnails[id] = thumbnail
        loaded[id] = nil
        let url = thumbURL(id), metaURL = metaURL(id)
        Task.detached(priority: .utility) { [weak self] in
            guard FileManager.default.fileExists(atPath: metaURL.path),
                  let jpg = thumbnail.jpegData(compressionQuality: 0.85),
                  (try? jpg.write(to: url, options: .atomic)) != nil else { return }
            let hash = sha256Hex(jpg)
            await MainActor.run { [weak self] in
                guard let self, let i = self.works.firstIndex(where: { $0.id == id }) else { return }
                self.works[i].thumbRev = UUID().uuidString
                var hashes = self.works[i].fileHashes ?? self.computeWorkHashes(id)
                hashes["thumb.jpg"] = hash
                self.works[i].fileHashes = hashes
                self.works[i].changedAt = Date()
                if self.pendingInk[id] == nil {
                    self.writeMeta(self.works[i])
                    self.sync()
                }
            }
        }
    }

    /// The ink files are on disk: only now is the work marked as having new ink, so syncing
    /// never sends a record that is ahead of its files.
    private func inkLanded(_ id: UUID, hashes: [String: String]? = nil, bumpedThumb: Bool = true) {
        guard let i = works.firstIndex(where: { $0.id == id }) else { return }
        works[i].inkRev = UUID().uuidString
        if bumpedThumb { works[i].thumbRev = UUID().uuidString }
        works[i].fileHashes = hashes ?? computeWorkHashes(id)
        works[i].changedAt = Date()
        writeMeta(works[i])
        sync()
    }

    // MARK: Copybook

    /// 字帖: the picture a work is written over, kept as the image file it is; nil takes it away.
    func saveCopybook(_ picture: Data?, for work: Artwork) {
        let id = work.id
        let url = copybookURL(id)
        if let picture {
            try? FileManager.default.createDirectory(at: dir(id), withIntermediateDirectories: true)
            if (try? picture.write(to: url, options: .atomic)) != nil,
               let i = works.firstIndex(where: { $0.id == id }) {
                var hashes = works[i].fileHashes ?? computeWorkHashes(id)
                hashes[CloudSync.copybookFile] = sha256Hex(picture)
                works[i].fileHashes = hashes
            }
        } else {
            try? FileManager.default.removeItem(at: url)
            if let i = works.firstIndex(where: { $0.id == id }) {
                works[i].fileHashes?.removeValue(forKey: CloudSync.copybookFile)
            }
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
        return Self.readInk(inkURL(work.id), bytes: work.inkWidth * work.inkHeight * 8)
    }

    /// How the work's ink was written, if that was recorded.
    func loadRecording(for work: Artwork) -> InkRecording? {
        if let pending = pendingInk[work.id] { return pending.recording }
        return Self.readRecording(strokesURL(work.id))
    }

    /// All that goes on the desk with a work: its ink, the detail layer and how it was written.
    /// Read and unpacked off the main thread, a hundred megabytes of it for a big sheet, so
    /// that the sheet on its way from the gallery to the desk does not stand still meanwhile.
    func loadSheet(for work: Artwork) async -> (ink: Data?, fine: Data?, recording: InkRecording?) {
        // Still on its way to the disk: what is held here is the newest.
        guard pendingInk[work.id] == nil else {
            return (loadInk(for: work), loadFine(for: work), loadRecording(for: work))
        }
        let ink = inkURL(work.id), fine = fineURL(work.id), strokes = strokesURL(work.id)
        let bytes = work.inkWidth * work.inkHeight * 8
        return await Task.detached(priority: .userInitiated) {
            (Self.readInk(ink, bytes: bytes), Self.readFine(fine), Self.readRecording(strokes))
        }.value
    }

    private nonisolated static func readInk(_ url: URL, bytes: Int) -> Data? {
        guard let packed = try? Data(contentsOf: url),
              let raw = try? (packed as NSData).decompressed(using: .lzfse) as Data,
              raw.count == bytes else { return nil }
        return raw
    }

    private nonisolated static func readFine(_ url: URL) -> Data? {
        guard let packed = try? Data(contentsOf: url) else { return nil }
        return try? (packed as NSData).decompressed(using: .lzfse) as Data
    }

    private nonisolated static func readRecording(_ url: URL) -> InkRecording? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return InkRecording.decode(data)
    }

    /// The ink is not on disk but the recording can write it again. The sample works come with
    /// their recordings only, and get their ink this way.
    private func needsInkRebuild(_ work: Artwork) -> Bool {
        pendingInk[work.id] == nil && preparing[work.id] == nil
            && !FileManager.default.fileExists(atPath: inkURL(work.id).path)
            && (loadRecording(for: work)?.isReplayable ?? false)
    }

    /// The welcome has been seen through: what was put off for it starts now.
    func welcomed() {
        if OnboardingView.wanted { prepareInk() }
    }

    /// Writes the ink of every work that has a recording but no ink yet, newest first, one at a
    /// time. Until its ink is down a work is listed in `preparing` and cannot be opened.
    private func prepareInk() {
        // One run at a time: each rebuild takes a renderer of its own. Works that arrive
        // meanwhile are picked up when this run ends.
        guard !preparingInk else { return }
        let waiting = works.filter(needsInkRebuild)
        guard !waiting.isEmpty else { return }
        preparingInk = true
        var tokens: [UUID: UInt64] = [:]
        for work in waiting {
            preparing[work.id] = 0
            tokens[work.id] = cloud.beginWriting(work.id)
        }
        let writeTokens = tokens
        Task {
            for work in waiting {
                await rebuildInk(for: work)
                preparing[work.id] = nil
                if let token = writeTokens[work.id] {
                    cloud.endWriting(work.id, token: token)
                }
            }
            preparingInk = false
            sync()
            prepareInk()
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
        let weakSelf: ArtworkStore? = self
        await Task.detached(priority: .userInitiated) {
            let result = InkRebuild.run(recording, paper: paper, guide: guide, widthCM: widthCM, heightCM: heightCM,
                                        detail: detail) { p in
                Task { @MainActor in
                    if weakSelf?.preparing[id] != nil { weakSelf?.preparing[id] = p }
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
        return Self.readFine(fineURL(work.id))
    }
}
