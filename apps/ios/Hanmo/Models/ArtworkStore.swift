import SwiftUI

/// File-backed library of works: `Documents/works/<id>/{meta.json, ink.bin, thumb.jpg}`.
@MainActor
final class ArtworkStore: ObservableObject {
    @Published private(set) var works: [Artwork] = []
    @Published private(set) var folders: [WorkFolder] = []
    /// Freshly rendered thumbnails, so the gallery does not wait for the file to land.
    @Published private(set) var thumbnails: [UUID: UIImage] = [:]

    private let root: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        root = docs.appendingPathComponent("works", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        load()
    }

    private func dir(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    func thumbURL(_ id: UUID) -> URL { dir(id).appendingPathComponent("thumb.jpg") }
    private func inkURL(_ id: UUID) -> URL { dir(id).appendingPathComponent("ink.bin") }
    private func fineURL(_ id: UUID) -> URL { dir(id).appendingPathComponent("fine.bin") }
    private var foldersURL: URL { root.appendingPathComponent("folders.json") }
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
        if let data = try? Data(contentsOf: foldersURL), let saved = try? decoder.decode([WorkFolder].self, from: data) {
            folders = saved
        }
        // A work whose folder is gone belongs on the top level.
        let known = Set(folders.map(\.id))
        for i in works.indices where works[i].folderID.map({ !known.contains($0) }) == true {
            works[i].folderID = nil
            writeMeta(works[i])
        }
    }

    // MARK: Folders

    private func writeFolders() {
        if let data = try? JSONEncoder().encode(folders) {
            try? data.write(to: foldersURL, options: .atomic)
        }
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
        writeFolders()
    }

    /// Removes the folder only; what was in it goes back to the top level.
    func deleteFolder(_ id: UUID) {
        move(Set(works(in: id).map(\.id)), to: nil)
        folders.removeAll { $0.id == id }
        writeFolders()
    }

    func move(_ ids: Set<UUID>, to folder: UUID?) {
        for i in works.indices where ids.contains(works[i].id) && works[i].folderID != folder {
            works[i].folderID = folder
            writeMeta(works[i])
        }
    }

    func delete(_ ids: Set<UUID>) {
        for work in works where ids.contains(work.id) { delete(work) }
    }

    @discardableResult
    func create(title: String, paperID: String, size: PaperSize, guide: GuideConfig) -> Artwork {
        let work = Artwork(title: title, paperID: paperID, widthCM: size.widthCM, heightCM: size.heightCM, guide: guide)
        try? FileManager.default.createDirectory(at: dir(work.id), withIntermediateDirectories: true)
        writeMeta(work)
        works.insert(work, at: 0)
        return work
    }

    /// A second copy of a work, ink and all, filed next to the original.
    @discardableResult
    func duplicate(_ work: Artwork) -> Artwork {
        var copy = work
        copy.id = UUID()
        copy.title = work.title + " 副本"
        copy.createdAt = Date()
        copy.updatedAt = Date()
        // Everything the work has on disk goes along; the record is then written over.
        do {
            try FileManager.default.copyItem(at: dir(work.id), to: dir(copy.id))
        } catch {
            try? FileManager.default.createDirectory(at: dir(copy.id), withIntermediateDirectories: true)
        }
        // A thumbnail still on its way to disk exists only here.
        if let fresh = thumbnails[work.id] { thumbnails[copy.id] = fresh }
        update(copy)
        return copy
    }

    func update(_ work: Artwork) {
        writeMeta(work)
        if let i = works.firstIndex(where: { $0.id == work.id }) {
            works[i] = work
        } else {
            works.insert(work, at: 0)
        }
        works.sort { $0.updatedAt > $1.updatedAt }
    }

    func delete(_ work: Artwork) {
        try? FileManager.default.removeItem(at: dir(work.id))
        works.removeAll { $0.id == work.id }
        thumbnails[work.id] = nil
        loaded[work.id] = nil
    }

    private func writeMeta(_ work: Artwork) {
        if let data = try? JSONEncoder().encode(work) {
            try? data.write(to: metaURL(work.id), options: .atomic)
        }
    }

    /// Raw RGBA16F ink layer (absorbance), LZFSE-compressed on disk.
    /// `fine` is the display-resolution detail layer (see `PaperRenderer.fineData`).
    func saveInk(_ raw: Data, fine: Data?, thumbnail: UIImage?, for work: Artwork) {
        var work = work
        work.updatedAt = Date()
        update(work)
        if let thumbnail { thumbnails[work.id] = thumbnail }
        let inkURL = inkURL(work.id), thumbURL = thumbURL(work.id), fineURL = fineURL(work.id)
        Task.detached(priority: .utility) {
            if let packed = try? (raw as NSData).compressed(using: .lzfse) {
                try? (packed as Data).write(to: inkURL, options: .atomic)
            }
            if let fine, let packed = try? (fine as NSData).compressed(using: .lzfse) {
                try? (packed as Data).write(to: fineURL, options: .atomic)
            }
            if let jpg = thumbnail?.jpegData(compressionQuality: 0.85) {
                try? jpg.write(to: thumbURL, options: .atomic)
            }
        }
    }

    func loadInk(for work: Artwork) -> Data? {
        guard let packed = try? Data(contentsOf: inkURL(work.id)),
              let raw = try? (packed as NSData).decompressed(using: .lzfse) as Data,
              raw.count == work.inkWidth * work.inkHeight * 8 else { return nil }
        return raw
    }

    func loadFine(for work: Artwork) -> Data? {
        guard let packed = try? Data(contentsOf: fineURL(work.id)) else { return nil }
        return try? (packed as NSData).decompressed(using: .lzfse) as Data
    }
}
