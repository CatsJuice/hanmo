import SceneKit
import UIKit

/// 印章: pictures of the seal and its paste as things, rendered ahead of time by
/// design/seal/make_art.py and kept in the app's Seals folder.
enum SealArt {
    private static var kept: [String: UIImage] = [:]

    static func picture(_ name: String) -> UIImage? {
        if let image = kept[name] { return image }
        guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Seals"),
              let image = UIImage(contentsOfFile: url.path) else { return nil }
        kept[name] = image
        return image
    }

    /// The top of a jade seal of this shape (width over height), seen from straight above, as it
    /// is while it is held down on the paper: the stone sloped in on four sides to a flat top,
    /// with a bridge across it for the cord and the cord's tassel lying toward the hand.
    static func top(aspect: Double) -> CGImage? {
        picture(aspect < 0.75 ? "stone-top-tall" : "stone-top")?.cgImage
    }

    /// A seal held to show its face, the whole stone lying away behind it.
    struct Face {
        /// The stone with its face bare.
        let bare: UIImage
        /// The face with paste on it: a piece of the same picture, and where it sits in the
        /// whole, in shares of the whole from its top left.
        let pasted: UIImage
        let pastedFrame: CGRect
        /// Where the corners of the print fall in the picture (the print's top left, top
        /// right, bottom right, bottom left), in the same shares. The face reads backward, so
        /// they do not run the way a picture's corners do.
        let corners: [CGPoint]
        /// Nothing is cut in the face of this picture: it is the stone alone, and what is cut
        /// in the seal is laid over it.
        var plain = false
    }

    static func face(of seal: Seal) -> Face? {
        if let kept = faces[seal.id] { return kept }
        // Only the seals the app comes with have a picture of their own.
        if !seal.made, let own = face(named: seal.id) {
            faces[seal.id] = own
            return own
        }
        guard let url = seal.faceURL, let print = UIImage(contentsOfFile: url.path) else { return nil }
        let name = print.size.width < print.size.height * 0.75 ? "blank-tall" : "blank"
        guard var bare = face(named: name) else { return nil }
        bare.plain = true
        faces[seal.id] = bare
        return bare
    }

    private static func face(named name: String) -> Face? {
        if let kept = faces["#" + name] { return kept }
        struct Place: Decodable {
            let corners: [[Double]]
            let on: [Double]
        }
        guard let bare = picture("face-\(name)"), let pasted = picture("face-\(name)-on"),
              let url = Bundle.main.url(forResource: "face-\(name)", withExtension: "json", subdirectory: "Seals"),
              let data = try? Data(contentsOf: url), let place = try? JSONDecoder().decode(Place.self, from: data),
              place.corners.count == 4, place.corners.allSatisfy({ $0.count == 2 }), place.on.count == 4 else { return nil }
        let face = Face(bare: bare, pasted: pasted,
                        pastedFrame: CGRect(x: place.on[0], y: place.on[1], width: place.on[2], height: place.on[3]),
                        corners: place.corners.map { CGPoint(x: $0[0], y: $0[1]) })
        faces["#" + name] = face
        return face
    }
    private static var faces: [String: Face] = [:]

    /// The seal lying on its side, its face to the left.
    static var side: UIImage? { picture("stone-side") }
    /// 印泥盒: the porcelain box of paste with its lid off, from above.
    static var pasteBox: UIImage? { picture("paste-box") }
}

extension SealArt {
    /// Whether there is a stone with sides to show, rather than pictures of one.
    static let solid = Bundle.main.url(forResource: "stone-model", withExtension: "bin", subdirectory: "Seals") != nil
    /// How much room the shadow's picture has round the stone's, as a part of its height.
    static let sideShadePad: CGFloat = 0.3
    /// The stone lying on its side as the soft dark it throws on what it lies on.
    static let sideShade: UIImage? = {
        guard let side, let cg = side.cgImage else { return nil }
        let pad = side.size.height * sideShadePad
        let size = CGSize(width: side.size.width + pad * 2, height: side.size.height + pad * 2)
        let dark = CIImage(cgImage: cg)
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0)])
            .transformed(by: CGAffineTransform(translationX: pad, y: pad))
            .applyingGaussianBlur(sigma: Double(side.size.height) * 0.09)
        guard let out = CIContext().createCGImage(dark, from: CGRect(origin: .zero, size: size)) else { return nil }
        return UIImage(cgImage: out)
    }()
}

extension SealArt {
    /// The stone as a shape to turn: three corners to a triangle, a picture wrapped round it
    /// with the light already in it.
    static func model(aspect: Double) -> SCNGeometry? {
        let name = aspect < 0.75 ? "stone-model-tall" : "stone-model"
        let step = 5 * MemoryLayout<Float32>.size
        guard let url = Bundle.main.url(forResource: name, withExtension: "bin", subdirectory: "Seals"),
              let data = try? Data(contentsOf: url), data.count >= 4 else { return nil }
        let count = Int(data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        guard count > 0, data.count >= 4 + count * step, let skin = picture(name) else { return nil }
        let body = data.subdata(in: 4..<(4 + count * step))
        let places = SCNGeometrySource(data: body, semantic: .vertex, vectorCount: count, usesFloatComponents: true,
                                       componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: step)
        let wrap = SCNGeometrySource(data: body, semantic: .texcoord, vectorCount: count, usesFloatComponents: true,
                                     componentsPerVector: 2, bytesPerComponent: 4, dataOffset: 12, dataStride: step)
        let shape = SCNGeometry(sources: [places, wrap],
                                elements: [SCNGeometryElement(indices: (0..<UInt32(count)).map { $0 }, primitiveType: .triangles)])
        let stuff = SCNMaterial()
        stuff.lightingModel = .constant
        stuff.diffuse.contents = skin
        stuff.diffuse.mipFilter = .linear
        // Drawn only inside a box of the screen, in its pixels: see `SealStoneView.cut`.
        stuff.shaderModifiers = [.fragment: """
            #pragma arguments
            float cutLeft;
            float cutRight;
            float cutTop;
            float cutBottom;
            #pragma body
            if (in.fragmentPosition.x < cutLeft || in.fragmentPosition.x > cutRight
                || in.fragmentPosition.y < cutTop || in.fragmentPosition.y > cutBottom) {
                discard_fragment();
            }
            """]
        shape.materials = [stuff]
        return shape
    }
}

/// The stone itself, over everything: lying on the rest among the brushes until it is pressed
/// to the sheet, when it flies there, turning to stand on its face under the eye, and back to
/// the rest when it is lifted.
final class SealStoneView: SCNView {
    /// How long the stone is from face to the top of the beast, its face being one across.
    private static let length: Float = 2.75
    /// Lying along the rest, its face to the left and its side to the eye.
    private static let lying = simd_quatf(angle: .pi / 2, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: .pi / 2, axis: SIMD3(0, 0, 1))

    private let stone = SCNNode()
    private let eye = SCNNode()
    private let lens = SCNCamera()
    private var shown: Bool?
    private var cutTo: CGRect?? = nil

    init() {
        super.init(frame: .zero, options: nil)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        antialiasingMode = .multisampling4X
        let scene = SCNScene()
        scene.rootNode.addChildNode(stone)
        // Flat on: a point of the scene is a point of the screen, wherever on it the stone is.
        lens.usesOrthographicProjection = true
        lens.zNear = 1
        lens.zFar = 8000
        eye.camera = lens
        eye.position = SCNVector3(0, 0, 4000)
        scene.rootNode.addChildNode(eye)
        self.scene = scene
        pointOfView = eye
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        lens.orthographicScale = Double(max(bounds.height, 1) / 2)
    }

    /// Whether there is a stone of this shape to show.
    @discardableResult
    func take(aspect: Double) -> Bool {
        let tall = aspect < 0.75
        if shown != tall {
            stone.geometry = SealArt.model(aspect: aspect)
            shown = tall
            let box = cutTo ?? nil
            cutTo = nil
            cut(box)
        }
        return stone.geometry != nil
    }

    /// Draws the stone only inside `box`, in this view's points; nil draws all of it.
    func cut(_ box: CGRect?) {
        if let cutTo, cutTo == box { return }
        cutTo = box
        guard let stuff = stone.geometry?.firstMaterial else { return }
        let k = contentScaleFactor
        let far: CGFloat = 1e6
        let b = box.map { CGRect(x: $0.minX * k, y: $0.minY * k, width: $0.width * k, height: $0.height * k) }
            ?? CGRect(x: -far, y: -far, width: 2 * far, height: 2 * far)
        stuff.setValue(NSNumber(value: Float(b.minX)), forKey: "cutLeft")
        stuff.setValue(NSNumber(value: Float(b.maxX)), forKey: "cutRight")
        stuff.setValue(NSNumber(value: Float(b.minY)), forKey: "cutTop")
        stuff.setValue(NSNumber(value: Float(b.maxY)), forKey: "cutBottom")
    }

    /// `rest` is where it lies among the brushes and `at` where it stands on the sheet, its
    /// face `height` high there, all in this view's points. `fly` 0…1 is how far it has come
    /// from the one to the other. `down` 0…1 is how far it is pressed in; `tilt` which way it
    /// is rocked, x to the right and y down the screen, each -1…1.
    func pose(rest: CGRect, at: CGPoint, height: CGFloat, tilt: SIMD2<Float>, down: Float, fly: Float) {
        let e = fly * fly * (3 - 2 * fly)
        // It turns about the middle of its face, its head going the way of the lean.
        let standing = simd_quatf(angle: tilt.y * 0.08, axis: SIMD3(1, 0, 0)) * simd_quatf(angle: tilt.x * 0.08, axis: SIMD3(0, 1, 0))
        func place(_ p: CGPoint) -> SIMD3<Float> {
            SIMD3(Float(p.x - bounds.width / 2), Float(bounds.height / 2 - p.y), 0)
        }
        let lyingScale = Float(rest.width) * 0.94 / Self.length
        let from = place(CGPoint(x: rest.minX + rest.width * 0.03, y: rest.midY))
        let standingScale = Float(height) * (1 - 0.05 * down)
        // Up toward the eye on the way, as a hand carries it.
        let lift = 1 + 0.25 * sin(.pi * e)
        stone.simdOrientation = simd_slerp(Self.lying, standing, e)
        stone.simdPosition = simd_mix(from, place(at), SIMD3(repeating: e))
        stone.simdScale = SIMD3(repeating: (lyingScale + (standingScale - lyingScale) * e) * lift)
    }
}
