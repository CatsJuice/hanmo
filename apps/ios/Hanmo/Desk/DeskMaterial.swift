import SwiftUI

/// What the desk top is made of.
struct DeskMaterial: Identifiable, Hashable {
    var id: String
    var name: String
    var localizedName: String { localized(name) }
    /// 0 timber, 1 bamboo, 2 stone (see `deskSurface` in Surfaces.metal).
    var kind: Float
    var dark: RGB
    var light: RGB
    var plank: Float = 200
    var rings: Float = 5.5
    var sheen: Float = 0.5
    var knots: Float = 0.12

    /// Pale tops need dark lettering.
    var isLight: Bool { (dark.r + dark.g + dark.b + light.r + light.g + light.b) / 6 > 0.56 }
    /// Colour for lettering that sits straight on the desk.
    var textColor: Color {
        isLight ? Color(red: 0.2, green: 0.17, blue: 0.14) : Color(red: 0.95, green: 0.88, blue: 0.75)
    }
    var textShadow: Color { isLight ? .clear : .black.opacity(0.6) }

    /// Follows the system appearance: a white top by day, charcoal by night.
    static let automaticID = "auto"
    private static let automaticDark = DeskMaterial(id: automaticID, name: "默认", kind: 3,
                                                    dark: RGB(0.105, 0.107, 0.112), light: RGB(0.125, 0.127, 0.132), sheen: 0.3)

    static let presets: [DeskMaterial] = [
        DeskMaterial(id: automaticID, name: "默认", kind: 3, dark: RGB(0.93, 0.93, 0.92), light: RGB(0.955, 0.955, 0.95), sheen: 0.04),
        DeskMaterial(id: "white", name: "纯白", kind: 3, dark: RGB(0.93, 0.93, 0.92), light: RGB(0.955, 0.955, 0.95), sheen: 0.04),
        DeskMaterial(id: "mist", name: "雾灰", kind: 3, dark: RGB(0.74, 0.745, 0.75), light: RGB(0.78, 0.785, 0.79), sheen: 0.06),
        DeskMaterial(id: "black", name: "哑光黑", kind: 3, dark: RGB(0.085, 0.087, 0.092), light: RGB(0.105, 0.107, 0.112), sheen: 0.35),
        DeskMaterial(id: "maple", name: "浅枫木", kind: 0, dark: RGB(0.74, 0.62, 0.46), light: RGB(0.89, 0.80, 0.65),
                     plank: 4000, rings: 3.2, sheen: 0.12, knots: 0),
        DeskMaterial(id: "concrete", name: "水泥", kind: 4, dark: RGB(0.29, 0.29, 0.285), light: RGB(0.45, 0.45, 0.44), sheen: 0.12),
        DeskMaterial(id: "walnut", name: "胡桃木", kind: 0, dark: RGB(0.150, 0.088, 0.055), light: RGB(0.345, 0.215, 0.130)),
        DeskMaterial(id: "rosewood", name: "紫檀", kind: 0, dark: RGB(0.115, 0.038, 0.034), light: RGB(0.335, 0.115, 0.080),
                     plank: 4000, rings: 9, sheen: 0.8, knots: 0),
        DeskMaterial(id: "elm", name: "老榆木", kind: 0, dark: RGB(0.300, 0.205, 0.120), light: RGB(0.560, 0.420, 0.270),
                     plank: 250, rings: 3.6, sheen: 0.3, knots: 0.3),
        DeskMaterial(id: "ebony", name: "乌木", kind: 0, dark: RGB(0.036, 0.032, 0.030), light: RGB(0.135, 0.115, 0.100),
                     plank: 320, rings: 7.5, sheen: 0.9, knots: 0.04),
        DeskMaterial(id: "bamboo", name: "碳化竹", kind: 1, dark: RGB(0.270, 0.170, 0.085), light: RGB(0.520, 0.375, 0.200), sheen: 0.45),
        DeskMaterial(id: "slate", name: "青石", kind: 2, dark: RGB(0.105, 0.125, 0.135), light: RGB(0.265, 0.295, 0.305), sheen: 0.3),
    ]

    static func find(_ id: String, dark: Bool) -> DeskMaterial {
        if id == automaticID, dark { return automaticDark }
        return presets.first { $0.id == id } ?? presets[0]
    }
}

/// The desk the user has chosen, resolved for the current appearance.
@propertyWrapper
struct CurrentDesk: DynamicProperty {
    @AppStorage("deskMaterial") private var id = DeskMaterial.automaticID
    @Environment(\.colorScheme) private var scheme

    var wrappedValue: DeskMaterial { DeskMaterial.find(id, dark: scheme == .dark) }
    var projectedValue: Binding<String> { $id }
}

/// 毛毡的颜色
struct FeltColor: Identifiable, Hashable {
    var id: String
    var name: String
    var rgb: RGB

    static let presets: [FeltColor] = [
        FeltColor(id: "slate", name: "青灰", rgb: RGB(0.25, 0.27, 0.30)),
        FeltColor(id: "ink", name: "墨黑", rgb: RGB(0.11, 0.11, 0.12)),
        FeltColor(id: "navy", name: "藏青", rgb: RGB(0.12, 0.17, 0.29)),
        FeltColor(id: "pine", name: "松绿", rgb: RGB(0.14, 0.24, 0.19)),
        FeltColor(id: "camel", name: "驼色", rgb: RGB(0.55, 0.45, 0.33)),
        FeltColor(id: "wine", name: "绛红", rgb: RGB(0.36, 0.12, 0.13)),
        FeltColor(id: "cream", name: "米白", rgb: RGB(0.80, 0.77, 0.70)),
    ]

    static func find(_ id: String) -> FeltColor { presets.first { $0.id == id } ?? presets[0] }
}
