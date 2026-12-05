// Turns the iOS sample works into what the web version ships: for each sample a web meta.json,
// strokes.bin (the recording as gzipped JSON, its float data base64-encoded, as the web store
// keeps it) and the thumbnail, plus index.json listing them.
// Usage: swift design/samples/export_web.swift <SampleWorks dir> <out dir>
import Foundation

let args = CommandLine.arguments
guard args.count == 3 else { print("usage: export_web.swift <SampleWorks> <out>"); exit(1) }
let src = URL(fileURLWithPath: args[1]), out = URL(fileURLWithPath: args[2])
let fm = FileManager.default
/// Seconds since 2001 → milliseconds since 1970.
func ms(_ t: Any?) -> Double { ((t as? Double) ?? 0) * 1000 + 978_307_200_000 }

/// Plist values as JSON: data as base64 strings.
func jsonable(_ v: Any) -> Any {
    switch v {
    case let d as Data: return d.base64EncodedString()
    case let a as [Any]: return a.map(jsonable)
    case let m as [String: Any]: return m.mapValues(jsonable)
    default: return v
    }
}

var index: [String] = []
var ids: [String] = []
for slug in try fm.contentsOfDirectory(atPath: src.path).sorted() where !slug.hasPrefix(".") {
    let dir = src.appendingPathComponent(slug)
    guard let metaData = try? Data(contentsOf: dir.appendingPathComponent("meta.json")),
          let meta = try JSONSerialization.jsonObject(with: metaData) as? [String: Any],
          let packed = try? Data(contentsOf: dir.appendingPathComponent("strokes.bin")) else { continue }
    let plist = try (packed as NSData).decompressed(using: .lzfse) as Data
    let recording = try PropertyListSerialization.propertyList(from: plist, format: nil)
    let dest = out.appendingPathComponent(slug)
    try fm.createDirectory(at: dest, withIntermediateDirectories: true)
    var web: [String: Any] = [
        "id": (meta["id"] as! String).lowercased(),
        "title": meta["title"]!,
        "createdAt": ms(meta["createdAt"]),
        "updatedAt": ms(meta["updatedAt"]),
        "paperID": meta["paperID"]!,
        "widthCM": meta["widthCM"]!,
        "heightCM": meta["heightCM"]!,
        "guide": meta["guide"]!,
        "inkWidth": 0,
        "inkHeight": 0,
        "folderID": NSNull(),
        "replayable": true,
    ]
    // 特效：雪. The web version has no way to turn it on, only works that come with it.
    if let snow = meta["snow"] { web["snow"] = snow }
    try JSONSerialization.data(withJSONObject: web, options: [.prettyPrinted, .sortedKeys]).write(to: dest.appendingPathComponent("meta.json"))
    let json = fm.temporaryDirectory.appendingPathComponent("strokes-\(slug).json")
    try JSONSerialization.data(withJSONObject: jsonable(recording), options: [.sortedKeys]).write(to: json)
    let bin = dest.appendingPathComponent("strokes.bin")
    fm.createFile(atPath: bin.path, contents: nil)
    let gzip = Process()
    gzip.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
    gzip.arguments = ["-9nc", json.path]
    gzip.standardOutput = try FileHandle(forWritingTo: bin)
    try gzip.run()
    gzip.waitUntilExit()
    try? fm.removeItem(at: json)
    let thumb = dest.appendingPathComponent("thumb.jpg")
    try? fm.removeItem(at: thumb)
    try fm.copyItem(at: dir.appendingPathComponent("thumb.jpg"), to: thumb)
    index.append(slug)
    ids.append((meta["id"] as! String).lowercased())
    print("exported \(slug)")
}
try JSONSerialization.data(withJSONObject: index, options: []).write(to: out.appendingPathComponent("index.json"))
// Which works are samples: the gallery marks them, as the app does.
try JSONSerialization.data(withJSONObject: ids, options: []).write(to: out.appendingPathComponent("ids.json"))
