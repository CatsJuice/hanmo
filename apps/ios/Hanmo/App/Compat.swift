import SwiftUI

/// The app asks for iOS 17, where none of this is needed. These are the seams where iOS 16 would
/// get something plainer instead, kept for the day the minimum is lowered: they build for 16 but
/// have never run on it.
enum Compat {
    /// SwiftUI shader effects, from iOS 17 on. The launch argument `-legacyEffects` turns them
    /// off on a newer system, to look at what an older one shows.
    static let shaderEffects: Bool = {
        guard #available(iOS 17, *) else { return false }
        return !ProcessInfo.processInfo.arguments.contains("-legacyEffects")
    }()
}

extension View {
    /// `onChange` handing over the new value, in whichever form the system has.
    @ViewBuilder
    func onChanged<V: Equatable>(of value: V, _ action: @escaping (V) -> Void) -> some View {
        if #available(iOS 17, *) {
            onChange(of: value) { _, new in action(new) }
        } else {
            onChange(of: value, perform: action)
        }
    }
}

/// `withAnimation` with something to do once it has played. Before iOS 17 an animation cannot
/// say when it is done, so there the completion runs after `duration` seconds.
func withAnimation(_ animation: Animation, lasting duration: Double, _ body: () -> Void, completion: @escaping () -> Void) {
    if #available(iOS 17, *) {
        withAnimation(animation, body, completion: completion)
    } else {
        withAnimation(animation, body)
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: completion)
    }
}
