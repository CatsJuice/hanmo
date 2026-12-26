import SwiftUI

/// The "Made with AirBuild" credit that closes Settings: AirBuild's mark, cut from glass,
/// above one line. Tapping it opens AirBuild's site.
struct MadeWithAirBuild: View {
    private static let url = URL(string: "https://air.build/?utm_source=made-with-airbuild&utm_medium=ios-app")!

    @ScaledMetric(relativeTo: .footnote) private var logoSize = 30.0

    var body: some View {
        Link(destination: Self.url) {
            VStack(spacing: 8) {
                Color.clear
                    .frame(width: logoSize, height: logoSize)
                    .airBuildGlass()
                    .accessibilityHidden(true)
                Text("使用 AirBuild 制作")
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(.rect)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }
}

private extension View {
    /// The mark as a piece of system glass; a plain material where the system has none.
    @ViewBuilder
    func airBuildGlass() -> some View {
        if Perf.noGlass {
            background(Color(white: 0.5, opacity: 0.45), in: AirBuildMark())
        } else if #available(iOS 26, *) {
            glassEffect(.regular, in: AirBuildMark())
        } else {
            background(.regularMaterial, in: AirBuildMark())
        }
    }
}

/// AirBuild's logo: a rounded square and three discs joined around a rounded square hole.
/// Traced from AirBuild's own artwork, drawn on a 36-point square.
struct AirBuildMark: Shape {
    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let scale = side / 36
        let origin = CGPoint(x: rect.midX - side / 2, y: rect.midY - side / 2)
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: origin.x + x * scale, y: origin.y + y * scale)
        }
        let outline = Path { p in
            p.move(to: pt(12.5999, 0))
            p.addCurve(to: pt(16.1572, 0.3679), control1: pt(14.4901, 0), control2: pt(15.4352, 0.0001))
            p.addCurve(to: pt(17.6321, 1.8428), control1: pt(16.7922, 0.6915), control2: pt(17.3085, 1.2078))
            p.addCurve(to: pt(18, 5.4001), control1: pt(17.9999, 2.5648), control2: pt(18, 3.5099))
            p.addLine(to: pt(18, 7.838))
            p.addCurve(to: pt(18.037, 7.875), control1: pt(18, 7.8584), control2: pt(18.0166, 7.875))
            p.addCurve(to: pt(18.0739, 7.8424), control1: pt(18.0557, 7.875), control2: pt(18.0715, 7.861))
            p.addCurve(to: pt(27, 0), control1: pt(18.6419, 3.4186), control2: pt(22.4217, 0))
            p.addCurve(to: pt(36, 9), control1: pt(31.9706, 0), control2: pt(36, 4.0294))
            p.addCurve(to: pt(28.1945, 17.9212), control1: pt(36, 13.5656), control2: pt(32.6004, 17.3369))
            p.addCurve(to: pt(28.125, 17.9999), control1: pt(28.155, 17.9264), control2: pt(28.125, 17.96))
            p.addCurve(to: pt(28.1945, 18.0787), control1: pt(28.125, 18.0398), control2: pt(28.155, 18.0735))
            p.addCurve(to: pt(36, 27), control1: pt(32.6004, 18.663), control2: pt(36, 22.4344))
            p.addCurve(to: pt(27, 36), control1: pt(36, 31.9706), control2: pt(31.9706, 36))
            p.addCurve(to: pt(18.0787, 28.1944), control1: pt(22.4344, 36), control2: pt(18.6629, 32.6004))
            p.addCurve(to: pt(18, 28.125), control1: pt(18.0735, 28.1549), control2: pt(18.0399, 28.125))
            p.addCurve(to: pt(17.9213, 28.1944), control1: pt(17.9601, 28.125), control2: pt(17.9265, 28.1549))
            p.addCurve(to: pt(9, 36), control1: pt(17.3371, 32.6004), control2: pt(13.5656, 36))
            p.addCurve(to: pt(0, 27), control1: pt(4.0294, 36), control2: pt(0, 31.9706))
            p.addCurve(to: pt(7.8424, 18.0739), control1: pt(0, 22.4217), control2: pt(3.4186, 18.6419))
            p.addCurve(to: pt(7.875, 18.037), control1: pt(7.861, 18.0715), control2: pt(7.875, 18.0557))
            p.addCurve(to: pt(7.838, 18), control1: pt(7.875, 18.0166), control2: pt(7.8584, 18))
            p.addLine(to: pt(5.4001, 18))
            p.addCurve(to: pt(1.8428, 17.6321), control1: pt(3.5099, 18), control2: pt(2.5648, 17.9999))
            p.addCurve(to: pt(0.3679, 16.1572), control1: pt(1.2078, 17.3085), control2: pt(0.6915, 16.7922))
            p.addCurve(to: pt(0, 12.5999), control1: pt(0.0001, 15.4352), control2: pt(0, 14.4901))
            p.addLine(to: pt(0, 5.4001))
            p.addCurve(to: pt(0.3679, 1.8428), control1: pt(0, 3.5099), control2: pt(0.0001, 2.5648))
            p.addCurve(to: pt(1.8428, 0.3679), control1: pt(0.6915, 1.2078), control2: pt(1.2078, 0.6915))
            p.addCurve(to: pt(5.4001, 0), control1: pt(2.5648, 0.0001), control2: pt(3.5099, 0))
            p.addLine(to: pt(12.5999, 0))
            p.closeSubpath()
        }
        let hole = Path { p in
            p.move(to: pt(15.75, 11.25))
            p.addCurve(to: pt(12.7856, 11.5565), control1: pt(14.1749, 11.25), control2: pt(13.3872, 11.25))
            p.addCurve(to: pt(11.5565, 12.7856), control1: pt(12.2564, 11.8262), control2: pt(11.8262, 12.2564))
            p.addCurve(to: pt(11.25, 15.75), control1: pt(11.25, 13.3872), control2: pt(11.25, 14.1749))
            p.addLine(to: pt(11.25, 20.25))
            p.addCurve(to: pt(11.5565, 23.2144), control1: pt(11.25, 21.8251), control2: pt(11.25, 22.6128))
            p.addCurve(to: pt(12.7856, 24.4435), control1: pt(11.8262, 23.7436), control2: pt(12.2564, 24.1738))
            p.addCurve(to: pt(15.75, 24.75), control1: pt(13.3872, 24.75), control2: pt(14.1749, 24.75))
            p.addLine(to: pt(20.25, 24.75))
            p.addCurve(to: pt(23.2144, 24.4435), control1: pt(21.8251, 24.75), control2: pt(22.6128, 24.75))
            p.addCurve(to: pt(24.4435, 23.2144), control1: pt(23.7436, 24.1738), control2: pt(24.1738, 23.7436))
            p.addCurve(to: pt(24.75, 20.25), control1: pt(24.75, 22.6128), control2: pt(24.75, 21.8251))
            p.addLine(to: pt(24.75, 15.75))
            p.addCurve(to: pt(24.4435, 12.7856), control1: pt(24.75, 14.1749), control2: pt(24.75, 13.3872))
            p.addCurve(to: pt(23.2144, 11.5565), control1: pt(24.1738, 12.2564), control2: pt(23.7436, 11.8262))
            p.addCurve(to: pt(20.25, 11.25), control1: pt(22.6128, 11.25), control2: pt(21.8251, 11.25))
            p.addLine(to: pt(15.75, 11.25))
            p.closeSubpath()
        }
        // Cut out, not wound the other way, so the hole holds whatever fills the shape.
        return outline.subtracting(hole)
    }
}

#Preview {
    Form {
        Section("关于") { Text("版本") }
        Section { MadeWithAirBuild() }
    }
}
