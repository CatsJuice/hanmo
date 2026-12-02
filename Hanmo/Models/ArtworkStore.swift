import SwiftUI

/// File-backed library of works: `Documents/works/<id>/{meta.json, ink.bin, thumb.jpg}`.
@MainActor
final class ArtworkStore: ObservableObject {
    @Published private(set) var works: [Artwork] = []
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
    private func metaURL(_ id: UUID) -> URL { dir(id).appendingPathComponent("meta.json") }

    func thumbnail(for work: Artwork) -> UIImage? {
        thumbnails[work.id] ?? UIImage(contentsOfFile: thumbURL(work.id).path)
    }

    private func load() {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        works = dirs.compactMap { url in
            guard let data = try? Data(contentsOf: url.appendingPathComponent("meta.json")) else { return nil }
            return try? decoder.decode(Artwork.self, from: data)
        }
        .sorted { $0.updatedAt > $1.updatedAt }
    }

    @discardableResult
    func create(title: String, paperID: String, size: PaperSize, guide: GuideConfig) -> Artwork {
        let work = Artwork(title: title, paperID: paperID, widthCM: size.widthCM, heightCM: size.heightCM, guide: guide)
        try? FileManager.default.createDirectory(at: dir(work.id), withIntermediateDirectories: true)
        writeMeta(work)
        works.insert(work, at: 0)
        return work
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
    }

    private func writeMeta(_ work: Artwork) {
        if let data = try? JSONEncoder().encode(work) {
            try? data.write(to: metaURL(work.id), options: .atomic)
        }
    }

    /// Raw RGBA16F ink layer (absorbance), LZFSE-compressed on disk.
    func saveInk(_ raw: Data, thumbnail: UIImage?, for work: Artwork) {
        var work = work
        work.updatedAt = Date()
        update(work)
        if let thumbnail { thumbnails[work.id] = thumbnail }
        let inkURL = inkURL(work.id), thumbURL = thumbURL(work.id)
        Task.detached(priority: .utility) {
            if let packed = try? (raw as NSData).compressed(using: .lzfse) {
                try? (packed as Data).write(to: inkURL, options: .atomic)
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
}
