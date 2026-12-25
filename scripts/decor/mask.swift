// Turns a generated motif (dark on clear or on white) into the app's mask: white, with the
// motif's darkness as its alpha. `trim` crops to what is drawn, with a hair of margin.
// `duo`: the picture is black lines with pure blue accents; the blue goes to a second mask,
// out-accent.png, cropped the same, for the app to print in indigo beside the gold.
//
//   swift scripts/decor/mask.swift in.png out.png [trim|keep] [duo]

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count >= 3,
      let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[1]) as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
    print("usage: mask.swift in.png out.png [trim|keep] [duo]")
    exit(1)
}
let trim = args.count > 3 && args[3] == "trim"
let duo = args.count > 4 && args[4] == "duo"
let w = image.width, h = image.height
var px = [UInt8](repeating: 0, count: w * h * 4)
let space = CGColorSpaceCreateDeviceRGB()
px.withUnsafeMutableBytes { buf in
    let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // Over white, so a picture without a clear ground reads the same as one with.
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
}

var out = [UInt8](repeating: 0, count: w * h * 4)
var accent = [UInt8](repeating: 0, count: w * h * 4)
var minX = w, minY = h, maxX = -1, maxY = -1
for y in 0..<h {
    for x in 0..<w {
        let i = (y * w + x) * 4
        let r = Double(px[i]), g = Double(px[i + 1]), b = Double(px[i + 2])
        let lum = (0.299 * r + 0.587 * g + 0.114 * b) / 255
        // How blue it is, in a duo picture: that part is the accent, not the line.
        let blue = duo ? max(0, min(1, (b - max(r, g) - 40) / 150)) : 0
        // Darkness, with the faintest haze cut away and the rest stretched to full strength.
        let a = max(0, min(1, (1 - lum - 0.06) / 0.7)) * (1 - blue)
        let av = UInt8((blue * 255).rounded())
        accent[i] = av; accent[i + 1] = av; accent[i + 2] = av; accent[i + 3] = av
        let v = UInt8((a * 255).rounded())
        out[i] = v; out[i + 1] = v; out[i + 2] = v; out[i + 3] = v // premultiplied white
        if v > 24 || av > 24 {
            minX = min(minX, x); maxX = max(maxX, x)
            minY = min(minY, y); maxY = max(maxY, y)
        }
    }
}
var result: CGImage = out.withUnsafeMutableBytes { buf in
    let outCtx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    return outCtx.makeImage()!
}
var accentResult: CGImage = accent.withUnsafeMutableBytes { buf in
    let accentCtx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    return accentCtx.makeImage()!
}
if trim, maxX >= minX {
    let pad = 4
    // CGImage rows run from the top here, as the bitmap was filled.
    let rect = CGRect(x: max(0, minX - pad), y: max(0, minY - pad),
                      width: min(w, maxX + pad + 1) - max(0, minX - pad), height: min(h, maxY + pad + 1) - max(0, minY - pad))
    result = result.cropping(to: rect) ?? result
    accentResult = accentResult.cropping(to: rect) ?? accentResult
}
func save(_ image: CGImage, _ path: String) {
    guard let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil) else { exit(1) }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { exit(1) }
}
save(result, args[2])
if duo {
    let outURL = URL(fileURLWithPath: args[2])
    let ext = outURL.pathExtension.isEmpty ? "png" : outURL.pathExtension
    let stem = outURL.deletingPathExtension().path
    save(accentResult, "\(stem)-accent.\(ext)")
}
print("  \(result.width)×\(result.height)")
