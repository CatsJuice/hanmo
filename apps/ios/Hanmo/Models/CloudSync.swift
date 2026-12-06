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
    private let queue = DispatchQueue(label: "hanmo.cloud", qos: .utility)
    private var cloud: URL?
    private var resolved = false
    private var pending = false
    private var running = false
    /// Syncing is switched on. Only touched on `queue`.
    private var on = false
    private var query: NSMetadataQuery?
    private var observers: [NSObjectProtocol] = []
    /// Works that must not be overwritten from iCloud just now (the one open on the desk).
    private var held: Set<UUID> = []

    /// Called on the main thread.
    var onState: ((State) -> Void)?
    /// Called on the main thread after works on the device were replaced or removed.
    var onLocalChange: (() -> Void)?

    init(local: URL) {
        self.local = local
    }

    /// Stops syncing and watching the container. The works on the device and in iCloud stay as
    /// they are; `start()` picks up again from there.
    func stop() {
        query?.stop()
        query = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        // After any pass already under way, so its last word is not taken for the state.
        queue.async {
            self.on = false
            self.cloud = nil
            self.resolved = false
            self.pending = false
            DispatchQueue.main.async { self.onState?(.off) }
        }
    }

    /// Finds the container and starts watching it. Safe to call again when the account changes.
    func start() {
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
                guard !self.observers.isEmpty else { return }
                if available { self.watch() } else { self.onState?(.unavailable) }
            }
            if available { self.kickLocked() }
        }
        if observers.isEmpty {
            observers.append(NotificationCenter.default.addObserver(forName: .NSUbiquityIdentityDidChange, object: nil, queue: .main) { [weak self] _ in
                self?.start()
            })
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
        DispatchQueue.main.async { self.onState?(.syncing) }
        pending = false
        let result = pass()
        running = false
        #if DEBUG
        print("CloudSync pass: changedLocal \(result.changedLocal) waiting \(result.waiting)")
        #endif
        DispatchQueue.main.async {
            if result.changedLocal { self.onLocalChange?() }
            self.onState?(result.waiting ? .waiting : .idle(Date()))
        }
        guard on else { return }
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
            observers.append(NotificationCenter.default.addObserver(forName: name, object: q, queue: .main) { [weak self] _ in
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

    /// Two devices wrote the same file while apart: keep the version iCloud settled on.
    private func settle(_ url: URL) {
        guard let versions = NSFileVersion.unresolvedConflictVersionsOfItem(at: url), !versions.isEmpty else { return }
        for version in versions { version.isResolved = true }
        try? NSFileVersion.removeOtherVersionsOfItem(at: url)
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
        var gone = decode([String: Date].self, try? Data(contentsOf: localGone)) ?? [:]
        let goneBefore = gone
        var cloudGoneList: [String: Date] = [:]
        if names(in: cloud).contains("deleted.json") {
            guard present(cloudGone) else { return (false, true) }
            settle(cloudGone)
            cloudGoneList = decode([String: Date].self, read(cloudGone)) ?? [:]
            gone.merge(cloudGoneList) { max($0, $1) }
        }

        let localIDs = Set(names(in: local).filter { UUID(uuidString: $0) != nil })
        let cloudIDs = Set(names(in: cloudWorks).filter { UUID(uuidString: $0) != nil })

        for id in localIDs.union(cloudIDs) {
            let ldir = local.appendingPathComponent(id, isDirectory: true), cdir = cloudWorks.appendingPathComponent(id, isDirectory: true)
            let lmetaData = try? Data(contentsOf: ldir.appendingPathComponent("meta.json"))
            let lmeta = decode(Artwork.self, lmetaData)
            let cnames = cloudIDs.contains(id) ? names(in: cdir) : []
            var cmeta: Artwork?
            var cmetaData: Data?
            if cnames.contains("meta.json") {
                let url = cdir.appendingPathComponent("meta.json")
                guard present(url) else {
                    waiting = true
                    continue
                }
                settle(url)
                cmetaData = read(url)
                cmeta = decode(Artwork.self, cmetaData)
            }

            if let deletedAt = gone[id] {
                // Edited after it was deleted somewhere else: the edit wins and it stays.
                if [lmeta, cmeta].compactMap({ $0?.stamp }).contains(where: { $0 > deletedAt }) {
                    gone[id] = nil
                } else {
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
                // Up to iCloud. The ink only goes when it differs; the record goes last, so a
                // device reading meanwhile never sees a record ahead of its ink.
                try? fm.createDirectory(at: cdir, withIntermediateDirectories: true)
                if c == nil || c!.inkRev != l.inkRev {
                    for name in Self.workFiles {
                        if let data = try? Data(contentsOf: ldir.appendingPathComponent(name)) {
                            write(data, to: cdir.appendingPathComponent(name))
                        } else if name == "strokes.bin", cnames.contains(name) {
                            // The ink went on without a recording: the old one no longer matches.
                            remove(cdir.appendingPathComponent(name))
                        }
                    }
                }
                if c == nil || c!.copybook?.rev != l.copybook?.rev {
                    if l.copybook != nil, let data = try? Data(contentsOf: ldir.appendingPathComponent(Self.copybookFile)) {
                        write(data, to: cdir.appendingPathComponent(Self.copybookFile))
                    } else if cnames.contains(Self.copybookFile) {
                        remove(cdir.appendingPathComponent(Self.copybookFile))
                    }
                }
                if let lmetaData { write(lmetaData, to: cdir.appendingPathComponent("meta.json")) }
            case let (l, c?) where l == nil || c.stamp > l!.stamp:
                // Down from iCloud, unless that work is open on the desk right now.
                if let uuid = UUID(uuidString: id), held.contains(uuid) { continue }
                var files: [(String, Data)] = []
                var complete = true
                if l == nil || l!.inkRev != c.inkRev {
                    for name in Self.workFiles where cnames.contains(name) {
                        let url = cdir.appendingPathComponent(name)
                        guard present(url) else {
                            complete = false
                            continue
                        }
                        settle(url)
                        if let data = read(url) { files.append((name, data)) } else { complete = false }
                    }
                }
                let copybookChanged = l == nil || l!.copybook?.rev != c.copybook?.rev
                if copybookChanged, c.copybook != nil, cnames.contains(Self.copybookFile) {
                    let url = cdir.appendingPathComponent(Self.copybookFile)
                    if present(url) {
                        settle(url)
                        if let data = read(url) { files.append((Self.copybookFile, data)) } else { complete = false }
                    } else {
                        complete = false
                    }
                }
                guard complete, let cmetaData else {
                    waiting = true
                    continue
                }
                try? fm.createDirectory(at: ldir, withIntermediateDirectories: true)
                for (name, data) in files { try? data.write(to: ldir.appendingPathComponent(name), options: .atomic) }
                // New ink without a recording: an older recording here would not match it.
                if l != nil, l!.inkRev != c.inkRev, !files.contains(where: { $0.0 == "strokes.bin" }) {
                    try? fm.removeItem(at: ldir.appendingPathComponent("strokes.bin"))
                }
                if copybookChanged, c.copybook == nil {
                    try? fm.removeItem(at: ldir.appendingPathComponent(Self.copybookFile))
                }
                try? cmetaData.write(to: ldir.appendingPathComponent("meta.json"), options: .atomic)
                changedLocal = true
            default:
                break
            }
        }

        // Folders and 常用纸样: each one settled on its own, so two made on two devices both survive.
        func merge<T: SyncedItem>(_ type: T.Type, file: String) {
            let localFile = local.appendingPathComponent(file), cloudFile = cloud.appendingPathComponent(file)
            let lf = decode([T].self, try? Data(contentsOf: localFile)) ?? []
            var cf: [T] = []
            if names(in: cloud).contains(file) {
                guard present(cloudFile) else {
                    waiting = true
                    return
                }
                settle(cloudFile)
                cf = decode([T].self, read(cloudFile)) ?? []
            }
            var merged: [UUID: T] = [:]
            for item in lf + cf {
                if let deletedAt = gone[item.id.uuidString], deletedAt >= item.stamp { continue }
                if let have = merged[item.id], have.stamp >= item.stamp { continue }
                merged[item.id] = item
            }
            let list = merged.values.sorted { $0.createdAt < $1.createdAt }
            if let data = try? JSONEncoder().encode(list) {
                if list != lf {
                    try? data.write(to: localFile, options: .atomic)
                    changedLocal = true
                }
                if list != cf { write(data, to: cloudFile) }
            }
        }
        merge(WorkFolder.self, file: "folders.json")
        merge(SheetPreset.self, file: "presets.json")

        // The list of deletions, without what is too old to matter.
        let cutoff = Date().addingTimeInterval(-365 * 86400)
        gone = gone.filter { $0.value > cutoff }
        if let data = try? JSONEncoder().encode(gone) {
            if gone != goneBefore { try? data.write(to: localGone, options: .atomic) }
            if gone != cloudGoneList { write(data, to: cloudGone) }
        }
        return (changedLocal, waiting)
    }
}
