import SwiftUI

/// Whether popovers turn into sheets from the bottom, as they do on an iPhone.
enum Device {
    static let isPhone = UIDevice.current.userInterfaceIdiom == .phone

    /// A phone screen as big as a small tablet's: the inside of an iPhone Duo, opened out.
    static func isBigPhoneScreen(_ screen: UIScreen?) -> Bool {
        guard isPhone, let screen else { return false }
        return min(screen.bounds.width, screen.bounds.height) >= 600
    }
}

/// Tracks whether the process may submit Metal work right now, safe to query from any thread.
final class GPULifecycle: @unchecked Sendable {
    static let shared = GPULifecycle()

    private let lock = NSLock()
    private var backgrounded = false
    private var observers: [NSObjectProtocol] = []

    private init() {
        if Thread.isMainThread {
            backgrounded = MainActor.assumeIsolated { UIApplication.shared.applicationState == .background }
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
        ) { [weak self] _ in
            self?.setBackgrounded(true)
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil
        ) { [weak self] _ in
            self?.setBackgrounded(false)
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil
        ) { [weak self] _ in
            self?.setBackgrounded(false)
        })
    }

    private func setBackgrounded(_ value: Bool) {
        lock.lock()
        backgrounded = value
        lock.unlock()
    }

    @MainActor func start() {
        setBackgrounded(UIApplication.shared.applicationState == .background)
    }

    static var isAllowed: Bool {
        let s = shared
        s.lock.lock()
        let bg = s.backgrounded
        s.lock.unlock()
        if bg { return false }
        if Thread.isMainThread {
            return MainActor.assumeIsolated { UIApplication.shared.applicationState != .background }
        }
        return true
    }
}

/// An iPhone writes upright only; the opened-out inside of a Duo turns either way.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        guard Device.isPhone else { return .all }
        return Device.isBigPhoneScreen(window?.windowScene?.screen) ? .allButUpsideDown : .portrait
    }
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

/// Tells whether the device's hinge is part way open, as an iPhone Duo stood up like a laptop:
/// false where there is no hinge, or before iOS 27.1, which first reports it.
struct HingeReader: UIViewRepresentable {
    @Binding var partlyOpen: Bool

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        #if !targetEnvironment(simulator)
        if #available(iOS 27.1, *) {
            let binding = $partlyOpen
            view.addInteraction(UIHingeInteraction { _, update in
                let now = update.hinge?.status == .partiallyOpen
                if binding.wrappedValue != now { binding.wrappedValue = now }
            })
        }
        #endif
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}
