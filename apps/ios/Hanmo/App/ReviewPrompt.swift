import Foundation

/// When to ask for a rating in the App Store.
///
/// The system's own question is what gets shown, and the system decides whether it shows at
/// all: three times a year at most, and never in TestFlight. So it is asked for rarely and at a
/// moment that went well — back at the gallery, after a sheet has been shared — and never from
/// a button. The settings page's row goes to the store's page instead.
@MainActor
enum ReviewPrompt {
    /// The store's page for writing a review.
    static let writeURL = URL(string: "https://apps.apple.com/app/id6842090017?action=write-review")!

    /// Shares that went through before the first question.
    private static let sharesNeeded = 2
    /// The quiet between two questions.
    private static let rest: TimeInterval = 120 * 24 * 3600

    private static let sharesKey = "reviewShares"
    private static let versionKey = "reviewAskedVersion"
    private static let dateKey = "reviewAskedAt"

    /// A share went through since the app was opened.
    private static var sharedNow = false
    /// Something went against the user since the app was opened: a paywall, a failed export.
    private static var troubled = false

    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    /// A picture or a video left the app through the share sheet.
    static func shared() {
        let defaults = UserDefaults.standard
        defaults.set(defaults.integer(forKey: sharesKey) + 1, forKey: sharesKey)
        sharedNow = true
    }

    /// Not the day to ask: the user has just met a paywall or a failure.
    static func trouble() { troubled = true }

    /// True when this is the moment to ask, once: the caller then asks the system.
    static func claim(now: Date = Date()) -> Bool {
        let defaults = UserDefaults.standard
        guard sharedNow, !troubled,
              defaults.integer(forKey: sharesKey) >= sharesNeeded,
              defaults.string(forKey: versionKey) != version else { return false }
        let last = defaults.double(forKey: dateKey)
        guard last == 0 || now.timeIntervalSince1970 - last >= rest else { return false }
        defaults.set(version, forKey: versionKey)
        defaults.set(now.timeIntervalSince1970, forKey: dateKey)
        // One question a session at most, whatever the system did with it.
        sharedNow = false
        return true
    }
}
