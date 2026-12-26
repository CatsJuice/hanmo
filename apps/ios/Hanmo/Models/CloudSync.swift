import Foundation

/// Mirrors the library between this device and the app's iCloud container.
///
/// The works on the device stay the ones the app reads and writes, so nothing waits on the
/// network. In the background each work is compared with its copy in iCloud and the newer one
/// replaces the older; deletions travel as a list of what was deleted and when, so a work
/// removed on one device does not come back from another.
///
/// Layout in the container: `Documents/works/<id>/{meta.json, ink.bin, fine.bin, strokes.bin, thumb.jpg, copybook.img}`,
/// `Documents/folders.json`, `Documents/presets.json`, `Documents/deleted.json`.
/// Something kept in a list of its own beside the works, synced one item at a time.
protocol SyncedItem: Codable, Equatable {
    var id: UUID { get }
    var createdAt: Date { get }
    /// When it last changed.
    var stamp: Date { get }
}

extension WorkFolder: SyncedItem {}
extension SheetPreset: SyncedItem {}

final class CloudSync: @unchecked Sendable {
    enum State: Equatable {
        /// Syncing is switched off in the app (it is a Pro feature, and the user's to turn on).
        case off
        /// Not signed in to iCloud, or iCloud Drive is off for the app.
        case unavailable
        case syncing
        /// Everything matched at this time.
        case idle(Date)
        /// Some works are still being fetched by the system.
        case waiting
    }

    static let workFiles = ["ink.bin", "fine.bin", "strokes.bin", "thumb.jpg"]
    /// 字帖: the picture a work is written over. It travels when the record's `copybook.rev` differs.
    static let copybookFile = "copybook.img"

    private let local: URL
    private let localLock = NSLock()
    private let queue = DispatchQueue(label: "hanmo.cloud", qos: .utility)
    private var cloud: URL?
    private var resolved = false
    private var pending = false
    private var running = false
    /// Syncing is switched on. Only touched on `queue`.
    private var on = false
    /// Main-thread mirror of whether syncing is currently enabled.
    private var wantedOn = false
    private var query: NSMetadataQuery?
    private var queryObservers: [NSObjectProtocol] = []
    private var identityObserver: NSObjectProtocol?
    /// Works that must not be synced right now (open on the desk or flushing a save).
    private var held: Set<UUID> = []
    /// Active write tokens per work (synchronized via `localLock`).
    private var activeWrites: [UUID: Set<UInt64>] = [:]
    private var nextWriteToken: UInt64 = 0
    /// Monotonic per-work save/reset generation so an in-flight sync pass detects saves that
    /// started (and even finished) after `pass()` inspected `meta.json`.
    private var saveGenerations: [UUID: UInt64] = [:]

    /// Called on the main thread.
    var onState: ((State) -> Void)?
    /// Called on the main thread after works on the device were replaced or removed.
    var onLocalChange: (() -> Void)?

    init(local: URL) {
        self.local = local
    }

    /// Serializes local JSON list reads/writes (`deleted.json`, `folders.json`, `presets.json`)
    /// between `@MainActor` (`ArtworkStore`) and the background sync queue.
    func withLocalLock<T>(_ body: () -> T) -> T {
        localLock.lock()
        defer { localLock.unlock() }
        return body()
    }

    @discardableResult
    func beginWriting(_ id: UUID) -> UInt64 {
        withLocalLock {
            nextWriteToken &+= 1
            let token = nextWriteToken
            activeWrites[id, default: []].insert(token)
            saveGenerations[id, default: 0] &+= 1
            return token
        }
    }

    func endWriting(_ id: UUID, token: UInt64) {
        withLocalLock {
            guard var set = activeWrites[id] else { return }
            set.remove(token)
            if set.isEmpty { activeWrites.removeValue(forKey: id) } else { activeWrites[id] = set }
        }
    }

    func cancelWriting(_ id: UUID) {
        withLocalLock {
            activeWrites.removeValue(forKey: id)
            saveGenerations[id, default: 0] &+= 1
        }
    }

    private func syncGuard(_ id: UUID?) -> (blocked: Bool, gen: UInt64) {
        guard let id else { return (false, 0) }
        return withLocalLock {
            (!(activeWrites[id]?.isEmpty ?? true), saveGenerations[id, default: 0])
        }
    }

    private func canCommitSync(_ id: UUID?, expectedGen: UInt64) -> Bool {
        guard let id else { return true }
        if held.contains(id) { return false }
        return withLocalLock {
            (activeWrites[id]?.isEmpty ?? true) && saveGenerations[id, default: 0] == expectedGen
        }
    }

    private func stopQuery() {
        query?.stop()
        query = nil
        queryObservers.forEach(NotificationCenter.default.removeObserver)
        queryObservers = []
    }

    /// Stops syncing and watching the container. The works on the device and in iCloud stay as
    /// they are; `start()` picks up again from there.
    func stop() {
        wantedOn = false
        stopQuery()
        if let obs = identityObserver {
            NotificationCenter.default.removeObserver(obs)
            identityObserver = nil
        }
        // After any pass already under way, so its last word is not taken for the state.
        queue.async {
            self.on = false
            self.cloud = nil
            self.resolved = false
            self.pending = false
            DispatchQueue.main.async {
                if !self.wantedOn { self.onState?(.off) }
            }
        }
    }

    /// Finds the container and starts watching it. Safe to call again when the account changes.
    func start() {
        wantedOn = true
        // Restart metadata query cleanly if called on account switch.
        stopQuery()
        if identityObserver == nil {
            identityObserver = NotificationCenter.default.addObserver(forName: .NSUbiquityIdentityDidChange, object: nil, queue: .main) { [weak self] _ in
                guard let self, self.wantedOn else { return }
                self.start()
            }
        }
        queue.async {
            self.on = true
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-fakeCloud"), i + 1 < args.count {
                // A plain folder standing in for iCloud, to try the merging without an account.
                self.cloud = URL(fileURLWithPath: args[i + 1], isDirectory: true)
            } else {
                self.cloud = FileManager.default.url(forUbiquityContainerIdentifier: nil)?
                    .appendingPathComponent("Documents", isDirectory: true)
            }
            self.resolved = true
            let available = self.cloud != nil
            #if DEBUG
            print("CloudSync container:", self.cloud?.path ?? "none")
            #endif
            DispatchQueue.main.async {
                // Switched off again meanwhile.
                guard self.wantedOn else { return }
                if available { self.watch() } else { self.onState?(.unavailable) }
            }
            if available { self.kickLocked() }
        }
    }

    /// Asks for a pass soon. Cheap; several calls close together make one pass.
    func kick(holding held: Set<UUID> = []) {
        queue.async {
            self.held = held
            self.kickLocked()
        }
    }

    private func kickLocked() {
        guard resolved, cloud != nil else { return }
        guard !running else {
            pending = true
            return
        }
        running = true
        // Let a burst of changes settle first.
        queue.asyncAfter(deadline: .now() + 0.8) { self.run() }
    }

    private func run() {
        guard on else {
            running = false
            return
        }
        DispatchQueue.main.async {
            if self.wantedOn { self.onState?(.syncing) }
        }
        pending = false
        let result = pass()
        running = false
        guard on else { return }
        #if DEBUG
        print("CloudSync pass: changedLocal \(result.changedLocal) waiting \(result.waiting)")
        #endif
        DispatchQueue.main.async {
            guard self.wantedOn else { return }
            if result.changedLocal { self.onLocalChange?() }
            self.onState?(result.waiting ? .waiting : .idle(Date()))
        }
        if pending {
            kickLocked()
        } else if result.waiting {
            // The system tells us when a download lands, but ask again anyway in case it does not.
            queue.asyncAfter(deadline: .now() + 6) { self.kickLocked() }
        }
    }

    /// iCloud reports changes made on other devices through a metadata query.
    private func watch() {
        guard query == nil, !ProcessInfo.processInfo.arguments.contains("-fakeCloud") else { return }
        let q = NSMetadataQuery()
        q.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        q.predicate = NSPredicate(format: "%K LIKE '*'", NSMetadataItemFSNameKey)
        for name in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            queryObservers.append(NotificationCenter.default.addObserver(forName: name, object: q, queue: .main) { [weak self] _ in
                self?.queue.async { self?.kickLocked() }
            })
        }
        q.start()
        query = q
    }

    // MARK: Files

    private func read(_ url: URL) -> Data? {
        var data: Data?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { url in
            data = try? Data(contentsOf: url)
        }
        return data
    }

    @discardableResult
    private func write(_ data: Data, to url: URL) -> Bool {
        var done = false
        var error: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &error) { url in
            done = (try? data.write(to: url, options: .atomic)) != nil
        }
        return done
    }

    private func remove(_ url: URL) {
        var error: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &error) { url in
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Names in a folder of the container, whether or not their contents have been fetched.
    /// A file not yet fetched may show up as `.name.icloud`.
    private func names(in dir: URL) -> [String] {
        let all = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return all.compactMap { name in
            if name.hasPrefix("."), name.hasSuffix(".icloud") { return String(name.dropFirst().dropLast(7)) }
            return name.hasPrefix(".") ? nil : name
        }
    }

    /// True when the file's contents are on the device; otherwise asks the system to fetch them.
    private func present(_ url: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            try? fm.startDownloadingUbiquitousItem(at: url)
            return false
        }
        let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus
        // No status at all: not an iCloud file (the stand-in folder), so it is simply there.
        if status == nil || status == .current { return true }
        try? fm.startDownloadingUbiquitousItem(at: url)
        return false
    }

    private struct ConflictBatch {
        var allVersions: [NSFileVersion] = []
        var readable: [(version: NSFileVersion, data: Data)] = []
        var unreadCount = 0
    }

    /// Reads unresolved conflict versions without marking them resolved yet; callers commit
    /// resolution only after the merged result has been decoded and persisted.
    private func readConflicts(_ url: URL) -> ConflictBatch {
        guard let versions = NSFileVersion.unresolvedConflictVersionsOfItem(at: url), !versions.isEmpty else {
            return ConflictBatch()
        }
        var batch = ConflictBatch(allVersions: versions)
        let fm = FileManager.default
        for version in versions {
            if let data = try? Data(contentsOf: version.url) {
                batch.readable.append((version, data))
            } else {
                try? fm.startDownloadingUbiquitousItem(at: version.url)
                batch.unreadCount += 1
            }
        }
        return batch
    }

    private func commitConflicts(_ resolved: [NSFileVersion], allVersions: [NSFileVersion], at url: URL) {
        guard !resolved.isEmpty else { return }
        for version in resolved { version.isResolved = true }
        if resolved.count == allVersions.count, allVersions.allSatisfy(\.isResolved) {
            try? NSFileVersion.removeOtherVersionsOfItem(at: url)
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data?) -> T? {
        guard let data else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    // MARK: One pass

    private func pass() -> (changedLocal: Bool, waiting: Bool) {
        guard let cloud else { return (false, false) }
        let fm = FileManager.default
        let cloudWorks = cloud.appendingPathComponent("works", isDirectory: true)
        try? fm.createDirectory(at: cloudWorks, withIntermediateDirectories: true)
        var changedLocal = false
        var waiting = false

        // What has been deleted, here or elsewhere.
        let localGone = local.appendingPathComponent("deleted.json"), cloudGone = cloud.appendingPathComponent("deleted.json")
        var gone = withLocalLock { decode([String: Date].self, try? Data(contentsOf: localGone)) ?? [:] }
        let goneBefore = gone
        var revived = Set<String>()
        var cloudGoneList: [String: Date] = [:]
        var goneConflicts = ConflictBatch()
        var mergedGoneVersions: [NSFileVersion] = []
        let cloudRootNames = names(in: cloud)
        if cloudRootNames.contains("deleted.json") {
            guard present(cloudGone) else { return (false, true) }
            goneConflicts = readConflicts(cloudGone)
            if goneConflicts.unreadCount > 0 { waiting = true }
            guard let rawGone = read(cloudGone), let parsedGone = decode([String: Date].self, rawGone) else {
                return (false, true)
            }
            cloudGoneList = parsedGone
            for item in goneConflicts.readable {
                if let d = decode([String: Date].self, item.data) {
                    cloudGoneList.merge(d) { max($0, $1) }
                    mergedGoneVersions.append(item.version)
                } else {
                    waiting = true
                }
            }
            gone.merge(cloudGoneList) { max($0, $1) }
        }

        // Merge folders and 常用纸样 BEFORE syncing works so newly downloaded works see their folders.
        func merge<T: SyncedItem>(_ type: T.Type, file: String) {
            let localFile = local.appendingPathComponent(file), cloudFile = cloud.appendingPathComponent(file)
            var cf: [T] = []
            var conflictItems: [T] = []
            var batch = ConflictBatch()
            var mergedVersions: [NSFileVersion] = []
            if cloudRootNames.contains(file) {
                guard present(cloudFile) else {
                    waiting = true
                    return
                }
                batch = readConflicts(cloudFile)
                if batch.unreadCount > 0 { waiting = true }
                guard let rawCloud = read(cloudFile), let decodedCloud = decode([T].self, rawCloud) else {
                    waiting = true
                    return
                }
                cf = decodedCloud
                for item in batch.readable {
                    if let decoded = decode([T].self, item.data) {
                        conflictItems += decoded
                        mergedVersions.append(item.version)
                    } else {
                        waiting = true
                    }
                }
            }
            var shouldWriteCloud = false
            var cloudPayload: Data?
            var localWriteOK = true
            withLocalLock {
                let lf: [T]
                if fm.fileExists(atPath: localFile.path) {
                    guard let rawLocal = try? Data(contentsOf: localFile), let decodedLocal = decode([T].self, rawLocal) else {
                        localWriteOK = false
                        return
                    }
                    lf = decodedLocal
                } else {
                    lf = []
                }
                let freshGone = decode([String: Date].self, try? Data(contentsOf: localGone)) ?? [:]
                var activeGone = gone
                activeGone.merge(freshGone) { max($0, $1) }
                var merged: [UUID: T] = [:]
                for item in lf + cf + conflictItems {
                    if let deletedAt = activeGone[item.id.uuidString], deletedAt >= item.stamp { continue }
                    if let have = merged[item.id], have.stamp >= item.stamp { continue }
                    merged[item.id] = item
                }
                let list = merged.values.sorted { $0.createdAt < $1.createdAt }
                guard let data = try? JSONEncoder().encode(list) else {
                    localWriteOK = false
                    return
                }
                if list != lf {
                    if (try? data.write(to: localFile, options: .atomic)) != nil {
                        changedLocal = true
                    } else {
                        localWriteOK = false
                        return
                    }
                }
                if list != cf || !mergedVersions.isEmpty {
                    shouldWriteCloud = true
                    cloudPayload = data
                }
            }
            guard localWriteOK else {
                waiting = true
                return
            }
            var cloudWriteOK = true
            if shouldWriteCloud, let cloudPayload {
                cloudWriteOK = write(cloudPayload, to: cloudFile)
            }
            if cloudWriteOK {
                commitConflicts(mergedVersions, allVersions: batch.allVersions, at: cloudFile)
            } else {
                waiting = true
            }
        }
        merge(WorkFolder.self, file: "folders.json")
        merge(SheetPreset.self, file: "presets.json")

        let localIDs = Set(names(in: local).filter { UUID(uuidString: $0) != nil })
        let cloudIDs = Set(names(in: cloudWorks).filter { UUID(uuidString: $0) != nil })

        for id in localIDs.union(cloudIDs) {
            let uuid = UUID(uuidString: id)
            if let uuid, held.contains(uuid) { continue }
            let initialGuard = syncGuard(uuid)
            if initialGuard.blocked { continue }
            let startGen = initialGuard.gen
            let ldir = local.appendingPathComponent(id, isDirectory: true), cdir = cloudWorks.appendingPathComponent(id, isDirectory: true)
            let lmetaData = try? Data(contentsOf: ldir.appendingPathComponent("meta.json"))
            let lmeta = decode(Artwork.self, lmetaData)
            let cnames = cloudIDs.contains(id) ? names(in: cdir) : []
            var cmeta: Artwork?
            var cmetaData: Data?
            var metaConflicts = ConflictBatch()
            let cmetaURL = cdir.appendingPathComponent("meta.json")
            if cnames.contains("meta.json") {
                guard present(cmetaURL) else {
                    waiting = true
                    continue
                }
                metaConflicts = readConflicts(cmetaURL)
                if metaConflicts.unreadCount > 0 { waiting = true }
                cmetaData = read(cmetaURL)
                cmeta = decode(Artwork.self, cmetaData)
            }

            if let deletedAt = gone[id] {
                // Edited after it was deleted somewhere else: the edit wins and it stays.
                if [lmeta, cmeta].compactMap({ $0?.stamp }).contains(where: { $0 > deletedAt }) {
                    gone[id] = nil
                    revived.insert(id)
                } else {
                    guard canCommitSync(uuid, expectedGen: startGen) else { continue }
                    if localIDs.contains(id) {
                        try? fm.removeItem(at: ldir)
                        changedLocal = true
                    }
                    if cloudIDs.contains(id) { remove(cdir) }
                    continue
                }
            }

            switch (lmeta, cmeta) {
            case (nil, nil):
                // A folder with no record in it yet: another device is still sending it.
                continue
            case let (l?, c) where c == nil || l.stamp > c!.stamp:
                // Up to iCloud. Abort if a new local save started since we read `meta.json`.
                guard canCommitSync(uuid, expectedGen: startGen) else { continue }
                try? fm.createDirectory(at: cdir, withIntermediateDirectories: true)
                var uploadMeta = l
                var computedHashes = uploadMeta.fileHashes ?? c?.fileHashes ?? [:]
                var uploadOK = true
                if uploadMeta.fileHashes == nil, c != nil, c!.inkRev == l.inkRev, c?.fileHashes == nil {
                    for name in Self.workFiles where cnames.contains(name) {
                        let url = cdir.appendingPathComponent(name)
                        if present(url), let data = read(url) {
                            computedHashes[name] = sha256Hex(data)
                        }
                    }
                }
                if c == nil || c!.inkRev != l.inkRev {
                    for name in Self.workFiles {
                        guard canCommitSync(uuid, expectedGen: startGen) else {
                            uploadOK = false
                            break
                        }
                        if let data = try? Data(contentsOf: ldir.appendingPathComponent(name)) {
                            let digest = sha256Hex(data)
                            if let want = l.fileHashes?[name], want != digest {
                                uploadOK = false
                                break
                            }
                            computedHashes[name] = digest
                            if !write(data, to: cdir.appendingPathComponent(name)) { uploadOK = false }
                        } else if l.fileHashes?[name] != nil {
                            // Expected companion file missing on disk: do not upload partial state.
                            uploadOK = false
                            break
                        } else if name == "ink.bin", let rev = l.inkRev, !rev.hasPrefix("sample-"), l.inkWidth > 0, l.inkHeight > 0 {
                            uploadOK = false
                            break
                        } else {
                            computedHashes.removeValue(forKey: name)
                            if (name == "strokes.bin" || name == "fine.bin"), cnames.contains(name) {
                                remove(cdir.appendingPathComponent(name))
                            }
                        }
                    }
                } else if c?.thumbRev != l.thumbRev || c?.fileHashes?["thumb.jpg"] != l.fileHashes?["thumb.jpg"] || l.fileHashes == nil {
                    if let thumb = try? Data(contentsOf: ldir.appendingPathComponent("thumb.jpg")) {
                        let digest = sha256Hex(thumb)
                        if let want = l.fileHashes?["thumb.jpg"], want != digest {
                            uploadOK = false
                        } else {
                            computedHashes["thumb.jpg"] = digest
                            if !write(thumb, to: cdir.appendingPathComponent("thumb.jpg")) { uploadOK = false }
                        }
                    } else if l.fileHashes?["thumb.jpg"] != nil {
                        uploadOK = false
                    }
                }
                if uploadOK, c == nil || c!.copybook?.rev != l.copybook?.rev {
                    if l.copybook != nil {
                        if let data = try? Data(contentsOf: ldir.appendingPathComponent(Self.copybookFile)) {
                            let digest = sha256Hex(data)
                            if let want = l.fileHashes?[Self.copybookFile], want != digest {
                                uploadOK = false
                            } else {
                                computedHashes[Self.copybookFile] = digest
                                if !write(data, to: cdir.appendingPathComponent(Self.copybookFile)) { uploadOK = false }
                            }
                        } else {
                            uploadOK = false
                        }
                    } else {
                        computedHashes.removeValue(forKey: Self.copybookFile)
                        if cnames.contains(Self.copybookFile) {
                            remove(cdir.appendingPathComponent(Self.copybookFile))
                        }
                    }
                }
                guard uploadOK, canCommitSync(uuid, expectedGen: startGen) else {
                    waiting = true
                    continue
                }
                if uploadMeta.fileHashes != computedHashes {
                    uploadMeta.fileHashes = computedHashes
                }
                let metaPayload = (uploadMeta == l ? lmetaData : nil) ?? (try? JSONEncoder().encode(uploadMeta))
                if let metaPayload, write(metaPayload, to: cmetaURL) {
                    commitConflicts(metaConflicts.readable.map(\.version), allVersions: metaConflicts.allVersions, at: cmetaURL)
                } else {
                    waiting = true
                }
            case let (l, c?) where l == nil || c.stamp > l!.stamp:
                // Down from iCloud, unless that work is open on the desk or writing to disk right now.
                guard canCommitSync(uuid, expectedGen: startGen) else { continue }
                var files: [(String, Data)] = []
                var pendingConflicts: [(url: URL, batch: ConflictBatch)] = [(cmetaURL, metaConflicts)]
                var complete = true
                let inkChanged = l == nil || l!.inkRev != c.inkRev
                let expected = c.fileHashes

                func fetchVerified(_ name: String, wantHash: String?) -> Data? {
                    let url = cdir.appendingPathComponent(name)
                    guard cnames.contains(name), present(url) else { return nil }
                    let batch = readConflicts(url)
                    if batch.unreadCount > 0 { waiting = true }
                    guard let data = read(url) else { return nil }
                    if let wantHash, sha256Hex(data) != wantHash {
                        // Cloud still holds the previous revision's payload under the same filename.
                        return nil
                    }
                    pendingConflicts.append((url, batch))
                    return data
                }

                if inkChanged {
                    if let expected {
                        for name in Self.workFiles {
                            guard let wantHash = expected[name] else { continue }
                            if let data = fetchVerified(name, wantHash: wantHash) {
                                files.append((name, data))
                            } else {
                                complete = false
                            }
                        }
                    } else {
                        // Legacy metadata without `fileHashes`: require expected files to be present
                        // and different from stale local copies when inkRev changed.
                        if let rev = c.inkRev, c.inkWidth > 0, c.inkHeight > 0 {
                            if rev.hasPrefix("sample-") {
                                if !cnames.contains("ink.bin"), !cnames.contains("strokes.bin") { complete = false }
                            } else if !cnames.contains("ink.bin") {
                                complete = false
                            }
                        }
                        if c.replayable == true, !cnames.contains("strokes.bin") {
                            complete = false
                        }
                        for name in Self.workFiles where cnames.contains(name) {
                            if let data = fetchVerified(name, wantHash: nil) {
                                if l != nil, (name == "ink.bin" || name == "strokes.bin"),
                                   let oldData = try? Data(contentsOf: ldir.appendingPathComponent(name)),
                                   oldData == data {
                                    complete = false
                                } else {
                                    files.append((name, data))
                                }
                            } else {
                                complete = false
                            }
                        }
                    }
                } else {
                    // Ink did not change, but `thumb.jpg` may have been updated (e.g. snow drift).
                    let wantThumbHash = expected?["thumb.jpg"]
                    let localThumbData = try? Data(contentsOf: ldir.appendingPathComponent("thumb.jpg"))
                    let localThumbHash = l?.fileHashes?["thumb.jpg"] ?? localThumbData.map(sha256Hex)
                    let thumbRevDiffers = c.thumbRev != l?.thumbRev && c.thumbRev != nil
                    let hashDiffers = wantThumbHash != nil && wantThumbHash != localThumbHash
                    if thumbRevDiffers || hashDiffers {
                        if let data = fetchVerified("thumb.jpg", wantHash: wantThumbHash) {
                            files.append(("thumb.jpg", data))
                        } else {
                            complete = false
                        }
                    } else if expected == nil, c.thumbRev == nil, cnames.contains("thumb.jpg") {
                        // Legacy peer updated thumbnail without `thumbRev` / `fileHashes`.
                        if let data = fetchVerified("thumb.jpg", wantHash: nil), data != localThumbData {
                            files.append(("thumb.jpg", data))
                        }
                    }
                }

                let copybookChanged = l == nil || l!.copybook?.rev != c.copybook?.rev
                if copybookChanged, c.copybook != nil {
                    if let data = fetchVerified(Self.copybookFile, wantHash: expected?[Self.copybookFile]) {
                        files.append((Self.copybookFile, data))
                    } else {
                        complete = false
                    }
                }
                guard complete, let cmetaData else {
                    waiting = true
                    continue
                }
                guard canCommitSync(uuid, expectedGen: startGen) else { continue }
                // Stage every downloaded file to `.sync.tmp` and verify before touching live files or meta.json.
                var stagedOK = (try? fm.createDirectory(at: ldir, withIntermediateDirectories: true)) != nil
                var tmpURLs: [(tmp: URL, dst: URL)] = []
                for (name, data) in files where stagedOK {
                    let tmp = ldir.appendingPathComponent(".\(name).sync.tmp")
                    let dst = ldir.appendingPathComponent(name)
                    if (try? data.write(to: tmp, options: .atomic)) != nil {
                        tmpURLs.append((tmp, dst))
                    } else {
                        stagedOK = false
                    }
                }
                let metaTmp = ldir.appendingPathComponent(".meta.json.sync.tmp")
                if stagedOK, (try? cmetaData.write(to: metaTmp, options: .atomic)) == nil {
                    stagedOK = false
                }
                guard stagedOK else {
                    for (tmp, _) in tmpURLs { try? fm.removeItem(at: tmp) }
                    try? fm.removeItem(at: metaTmp)
                    waiting = true
                    continue
                }
                var swapOK = true
                for (tmp, dst) in tmpURLs {
                    do {
                        if fm.fileExists(atPath: dst.path) {
                            _ = try fm.replaceItemAt(dst, withItemAt: tmp)
                        } else {
                            try fm.moveItem(at: tmp, to: dst)
                        }
                    } catch {
                        swapOK = false
                        try? fm.removeItem(at: tmp)
                    }
                }
                guard swapOK else {
                    try? fm.removeItem(at: metaTmp)
                    waiting = true
                    continue
                }
                if l != nil, inkChanged {
                    let keepStrokes = expected != nil ? expected?["strokes.bin"] != nil : files.contains(where: { $0.0 == "strokes.bin" })
                    let keepFine = expected != nil ? expected?["fine.bin"] != nil : files.contains(where: { $0.0 == "fine.bin" })
                    if !keepStrokes { try? fm.removeItem(at: ldir.appendingPathComponent("strokes.bin")) }
                    if !keepFine { try? fm.removeItem(at: ldir.appendingPathComponent("fine.bin")) }
                }
                if copybookChanged, c.copybook == nil {
                    try? fm.removeItem(at: ldir.appendingPathComponent(Self.copybookFile))
                }
                let metaDst = ldir.appendingPathComponent("meta.json")
                do {
                    if fm.fileExists(atPath: metaDst.path) {
                        _ = try fm.replaceItemAt(metaDst, withItemAt: metaTmp)
                    } else {
                        try fm.moveItem(at: metaTmp, to: metaDst)
                    }
                    changedLocal = true
                    for item in pendingConflicts {
                        commitConflicts(item.batch.readable.map(\.version), allVersions: item.batch.allVersions, at: item.url)
                    }
                } catch {
                    try? fm.removeItem(at: metaTmp)
                    waiting = true
                }
            default:
                break
            }
        }

        // The list of deletions, preserving any tombstones added on the main thread during `pass()`.
        let cutoff = Date().addingTimeInterval(-365 * 86400)
        var cloudGoneData: Data?
        var localGoneOK = true
        withLocalLock {
            let latestLocal = decode([String: Date].self, try? Data(contentsOf: localGone)) ?? [:]
            for (k, v) in latestLocal {
                if !revived.contains(k) || v > (goneBefore[k] ?? .distantPast) {
                    gone[k] = max(gone[k] ?? .distantPast, v)
                }
            }
            gone = gone.filter { $0.value > cutoff }
            guard let data = try? JSONEncoder().encode(gone) else {
                localGoneOK = false
                return
            }
            if gone != latestLocal {
                if (try? data.write(to: localGone, options: .atomic)) == nil {
                    localGoneOK = false
                    return
                }
            }
            if gone != cloudGoneList || !mergedGoneVersions.isEmpty { cloudGoneData = data }
        }
        var cloudGoneWriteOK = true
        if localGoneOK, let cloudGoneData {
            cloudGoneWriteOK = write(cloudGoneData, to: cloudGone)
        }
        if localGoneOK && cloudGoneWriteOK {
            commitConflicts(mergedGoneVersions, allVersions: goneConflicts.allVersions, at: cloudGone)
        } else {
            waiting = true
        }
        return (changedLocal, waiting)
    }
}
