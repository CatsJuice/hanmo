import SceneKit
import SwiftUI

/// The seal that is set under the welcome's "Hanmo" when it is written: the stone itself,
/// come down out of the air above the page onto it, pressed, and taken up again, leaving its
/// print. The stone is the one on the desk (`SealArt.model`), seen as it is there, from over
/// it; and the print is 翰墨之印, the first of the seals the app comes with.
struct HeroStamp: UIViewRepresentable {
    /// Where the middle of the print falls and how high it is, in the view's points.
    let at: CGPoint
    let height: CGFloat
    /// The stone is over its place, about to be pressed.
    let near: () -> Void
    /// The stone is down: the print is there under it.
    let struck: () -> Void
    /// The stone is gone.
    let done: () -> Void

    func makeUIView(context: Context) -> HeroStoneView { HeroStoneView() }

    func updateUIView(_ view: HeroStoneView, context: Context) {
        view.stamp(at: at, height: height, near: near, struck: struck, done: done)
    }

    /// What the seal leaves: red where the stone stands, a little uneven as paste is. Nil
    /// where the app has no such seal to show.
    nonisolated(unsafe) static let print: (image: CGImage, aspect: Double)? = {
        guard let face = SealFace(Seal.builtIn[0]) else { return nil }
        let colour = Seal.pasteColor
        var rgba = [UInt8](repeating: 0, count: face.width * face.height * 4)
        for y in 0..<face.height {
            for x in 0..<face.width {
                let i = y * face.width + x
                let paste = 0.8 + 0.2 * SealNoise.value(Float(x) / 9, Float(y) / 9, 5)
                // Premultiplied.
                let a = Float(face.mask[i]) / 255 * min(1, paste)
                rgba[i * 4] = UInt8(colour.x * a * 255)
                rgba[i * 4 + 1] = UInt8(colour.y * a * 255)
                rgba[i * 4 + 2] = UInt8(colour.z * a * 255)
                rgba[i * 4 + 3] = UInt8(a * 255)
            }
        }
        guard let image = SealFace.image(rgba: rgba, width: face.width, height: face.height) else { return nil }
        return (image, face.aspect)
    }()

    /// Whether there is a stone and a print to do it with.
    static var possible: Bool { SealArt.solid && print != nil }
}

final class HeroStoneView: SCNView {
    private let stone = SCNNode()
    private let lens = SCNCamera()
    private var begun = false
    private var waiting: (() -> Void)?

    init() {
        super.init(frame: .zero, options: nil)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        antialiasingMode = .multisampling4X
        let scene = SCNScene()
        stone.geometry = SealArt.model(aspect: HeroStamp.print?.aspect ?? 1)
        // The stone's own material draws only inside a box of the screen: all of it, here.
        if let stuff = stone.geometry?.firstMaterial {
            let far: Float = 1e6
            stuff.setValue(NSNumber(value: -far), forKey: "cutLeft")
            stuff.setValue(NSNumber(value: far), forKey: "cutRight")
            stuff.setValue(NSNumber(value: -far), forKey: "cutTop")
            stuff.setValue(NSNumber(value: far), forKey: "cutBottom")
        }
        scene.rootNode.addChildNode(stone)
        // Flat on: a point of the scene is a point of the screen. The stone's coming near
        // is its growing, and its leaning shows its sides.
        lens.usesOrthographicProjection = true
        lens.zNear = 1
        lens.zFar = 8000
        let eye = SCNNode()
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
        if bounds.height > 1, let waiting {
            self.waiting = nil
            waiting()
        }
    }

    /// Once: the stone comes down on `at`, is pressed there and taken up.
    func stamp(at: CGPoint, height: CGFloat, near: @escaping () -> Void, struck: @escaping () -> Void, done: @escaping () -> Void) {
        guard !begun else { return }
        guard bounds.height > 1 else {
            waiting = { [weak self] in self?.stamp(at: at, height: height, near: near, struck: struck, done: done) }
            return
        }
        begun = true
        let down = SCNVector3(Float(at.x - bounds.width / 2), Float(bounds.height / 2 - at.y), 0)
        let size = CGFloat(height)
        // It comes up over the middle of the bottom edge of the screen and goes out there
        // again: near the eye and leaning, as a hand holds it, and far enough off that none
        // of it shows.
        let off = SCNVector3(0, -Float(bounds.height / 2) - Float(height) * 2.4 * 3.2, 0)
        stone.position = off
        stone.scale = SCNVector3(Float(size) * 2.4, Float(size) * 2.4, Float(size) * 2.4)
        stone.eulerAngles = SCNVector3(0.95, -0.3, 0.25)

        // Brought over its place and held there a moment, a little off the page.
        let over = SCNVector3(down.x, down.y + Float(height) * 0.1, 0)
        let fall = SCNAction.group([
            .move(to: over, duration: 0.62),
            .scale(to: size * 1.34, duration: 0.62),
            .rotateTo(x: 0.12, y: -0.07, z: 0, duration: 0.62, usesShortestUnitArc: true),
        ])
        fall.timingMode = .easeOut
        // Down, hard.
        let press = SCNAction.group([
            .move(to: down, duration: 0.1),
            .scale(to: size * 0.92, duration: 0.1),
            .rotateTo(x: 0, y: 0, z: 0, duration: 0.1, usesShortestUnitArc: true),
        ])
        press.timingMode = .easeIn
        let lift = SCNAction.group([
            .move(to: over, duration: 0.3),
            .scale(to: size * 1.3, duration: 0.3),
            .rotateTo(x: 0.1, y: 0.06, z: 0, duration: 0.3, usesShortestUnitArc: true),
        ])
        lift.timingMode = .easeOut
        let rise = SCNAction.group([
            .move(to: off, duration: 0.6),
            .scale(to: size * 2.4, duration: 0.6),
            .rotateTo(x: 0.85, y: 0.3, z: -0.25, duration: 0.6, usesShortestUnitArc: true),
        ])
        rise.timingMode = .easeIn
        isPlaying = true
        stone.runAction(.sequence([
            fall,
            .run { _ in DispatchQueue.main.async(execute: near) },
            .wait(duration: 0.32),
            press,
            .run { _ in DispatchQueue.main.async(execute: struck) },
            .wait(duration: 0.42),
            lift,
            .wait(duration: 0.1),
            rise,
            .run { [weak self] _ in
                DispatchQueue.main.async {
                    self?.isPlaying = false
                    done()
                }
            },
        ]))
    }
}
