import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

/// The sheet as a PNG for the share sheet, rendered only when it is actually asked for.
struct SheetPicture: Transferable {
    let canvas: CanvasController
    let title: String
    let guides: Bool

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .png) { picture in
            guard let image = await picture.canvas.picture(guides: picture.guides), let data = image.pngData() else {
                throw CocoaError(.fileWriteUnknown)
            }
            let name = picture.title.replacingOccurrences(of: "/", with: "-")
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("export", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent((name.isEmpty ? "翰墨" : name) + ".png")
            try data.write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}
