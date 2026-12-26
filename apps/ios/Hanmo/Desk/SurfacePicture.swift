import Metal
import SwiftUI

/// The desk top and the felt as still pictures, for systems without SwiftUI shader effects
/// (before iOS 17): the same functions in Surfaces.metal, run once into a texture instead of
/// live behind the view. A picture is drawn again only when its size or material changes.
enum SurfacePicture {
    private struct Uniforms {
        var size: SIMD2<Float>
        var scale: Float
        var kind: Float
        var dark: SIMD4<Float>
        var light: SIMD4<Float>
        var p: SIMD4<Float>
    }

    private static let device = MTLCreateSystemDefaultDevice()
    private static let queue = device?.makeCommandQueue()
    private static let library = device?.makeDefaultLibrary()
    /// A pipeline that could not be made is remembered as such, not tried again at every redraw.
    private static var pipelines: [String: MTLRenderPipelineState?] = [:]
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        // A few full screens' worth: both orientations of the desk, the felt, the swatches.
        cache.totalCostLimit = 160 << 20
        return cache
    }()

    static func desk(_ m: DeskMaterial, size: CGSize, scale: CGFloat) -> UIImage? {
        picture("deskSurfaceFragment", size: size, scale: scale, kind: m.kind, dark: m.dark, light: m.light,
                p: SIMD4(m.plank, m.rings, m.sheen, m.knots))
    }

    static func felt(_ color: RGB, size: CGSize, scale: CGFloat) -> UIImage? {
        picture("feltWoolFragment", size: size, scale: scale, kind: 0, dark: color, light: color, p: .zero)
    }

    static func goldInk(size: CGSize, scale: CGFloat) -> UIImage? {
        picture("goldInkSwatchFragment", size: size, scale: scale, kind: 0, dark: InkColor.gold.rgb, light: InkColor.gold.rgb, p: .zero)
    }

    private static func picture(_ fragment: String, size: CGSize, scale: CGFloat, kind: Float, dark: RGB, light: RGB, p: SIMD4<Float>) -> UIImage? {
        let w = Int((size.width * scale).rounded()), h = Int((size.height * scale).rounded())
        guard w > 0, h > 0, w <= 8192, h <= 8192 else { return nil }
        let key = "\(fragment) \(w)x\(h) \(kind) \(dark) \(light) \(p)" as NSString
        if let hit = cache.object(forKey: key) { return hit }

        guard let device, let queue, let pipeline = pipeline(fragment) else { return nil }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: desc), let commands = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        var uniforms = Uniforms(size: SIMD2(Float(size.width), Float(size.height)), scale: Float(scale), kind: kind,
                                dark: SIMD4(dark.vec, 1), light: SIMD4(light.vec, 1), p: p)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()

        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        texture.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        let picture = UIImage(cgImage: image, scale: scale, orientation: .up)
        cache.setObject(picture, forKey: key, cost: bytes.count)
        return picture
    }

    private static func pipeline(_ fragment: String) -> MTLRenderPipelineState? {
        if let made = pipelines[fragment] { return made }
        guard let device, let library else { return nil }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: "surfaceVertex")
        desc.fragmentFunction = library.makeFunction(name: fragment)
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        let made = try? device.makeRenderPipelineState(descriptor: desc)
        pipelines.updateValue(made, forKey: fragment)
        return made
    }
}
