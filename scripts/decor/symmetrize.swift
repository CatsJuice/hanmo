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
guard args.count >= 4, let n = Int(args[3]),
      let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[1]) as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
    print("usage: symmetrize.swift in.png out.png n [start]")
    exit(1)
}
let start = (args.count > 4 ? Double(args[4]) ?? 0 : 0) * .pi / 180
let side = max(image.width, image.height)
let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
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
    // The source wedge (k = 0) turned clockwise into place.
    ctx.translateBy(x: c.x, y: c.y)
    ctx.rotate(by: -Double(k) * step)
    ctx.draw(image, in: CGRect(x: -Double(image.width) / 2, y: -Double(image.height) / 2,
                               width: Double(image.width), height: Double(image.height)))
    ctx.restoreGState()
}
let result = ctx.makeImage()!
guard let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: args[2]) as CFURL, UTType.png.identifier as CFString, 1, nil) else { exit(1) }
CGImageDestinationAddImage(dest, result, nil)
CGImageDestinationFinalize(dest)
print("  \(side)×\(side)")
