// Makes a mask exactly radially symmetric: one wedge of it (n-fold, starting at `start` degrees,
// clockwise from up) is turned round the centre n times. The result is square, the motif
// centred on the middle of its bounding box. For medallions the model drew a little lopsided.
//
//   swift scripts/decor/symmetrize.swift in.png out.png n [start]

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count >= 4, let n = Int(args[3]), n > 0,
      let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[1]) as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
    print("usage: symmetrize.swift in.png out.png n [start]")
    exit(1)
}
let start = (args.count > 4 ? Double(args[4]) ?? 0 : 0) * .pi / 180
let w = image.width, h = image.height
let space = CGColorSpaceCreateDeviceRGB()
var px = [UInt8](repeating: 0, count: w * h * 4)
px.withUnsafeMutableBytes { buf in
    let srcCtx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                           space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    srcCtx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
}
var minX = w, minY = h, maxX = -1, maxY = -1
for y in 0..<h {
    for x in 0..<w where px[(y * w + x) * 4 + 3] > 16 {
        minX = min(minX, x); maxX = max(maxX, x)
        minY = min(minY, y); maxY = max(maxY, y)
    }
}
let cxImg = maxX >= minX ? Double(minX + maxX + 1) / 2 : Double(w) / 2
let cyImg = maxY >= minY ? Double(h) - Double(minY + maxY + 1) / 2 : Double(h) / 2
let side = max(w, h)
let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let c = CGPoint(x: Double(side) / 2, y: Double(side) / 2)
let step = 2 * Double.pi / Double(n)
let far = Double(side)
for k in 0..<n {
    ctx.saveGState()
    // The wedge this copy fills (in the output, y up), a hair wide so the seams close.
    let a0 = Double.pi / 2 - start - Double(k) * step + 0.004, a1 = a0 - step - 0.008
    let wedge = CGMutablePath()
    wedge.move(to: c)
    wedge.addLine(to: CGPoint(x: c.x + far * cos(a0), y: c.y + far * sin(a0)))
    wedge.addArc(center: c, radius: far, startAngle: a0, endAngle: a1, clockwise: true)
    wedge.closeSubpath()
    ctx.addPath(wedge)
    ctx.clip()
    // The source wedge (k = 0) turned clockwise into place, centred on the motif's bounding box.
    ctx.translateBy(x: c.x, y: c.y)
    ctx.rotate(by: -Double(k) * step)
    ctx.draw(image, in: CGRect(x: -cxImg, y: -cyImg, width: Double(w), height: Double(h)))
    ctx.restoreGState()
}
let result = ctx.makeImage()!
guard let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: args[2]) as CFURL, UTType.png.identifier as CFString, 1, nil) else { exit(1) }
CGImageDestinationAddImage(dest, result, nil)
guard CGImageDestinationFinalize(dest) else { exit(1) }
print("  \(side)×\(side)")
