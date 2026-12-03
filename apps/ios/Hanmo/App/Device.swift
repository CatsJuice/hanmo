import SwiftUI

/// Whether popovers turn into sheets from the bottom, as they do on an iPhone.
enum Device {
    static let isPhone = UIDevice.current.userInterfaceIdiom == .phone
}

/// A line under the bar's title, where the system has one (iOS 26 and later).
struct Subtitle: ViewModifier {
    var text: Text?

    func body(content: Content) -> some View {
        if #available(iOS 26, *), let text {
            content.navigationSubtitle(text)
        } else {
            content
        }
    }
}

/// A panel, which is a popover on the iPad, comes up from the bottom on an iPhone: this makes
/// that sheet as tall as the panel, or lets one that scrolls be pulled up.
private struct PhonePanel: ViewModifier {
    var scrolls: Bool
    @State private var height: CGFloat = 420

    func body(content: Content) -> some View {
        if !Device.isPhone {
            content
        } else if scrolls {
            content
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        } else {
            content
                .padding(.top, 10)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                .presentationDetents([.height(height)])
                .presentationDragIndicator(.visible)
        }
    }
}

extension View {
    func phonePanel(scrolls: Bool = false) -> some View { modifier(PhonePanel(scrolls: scrolls)) }
}
