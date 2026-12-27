import Foundation

public enum KinofinInfo {
    /// What each kind of Kinofin tells Jellyfin it is; other devices read the kind back from it.
    package enum ClientName: String {
        case mac = "Kinofin"
        case iPhone = "Kinofin iPhone"
        case iPad = "Kinofin iPad"
        case tv = "Kinofin TV"
    }

    /// The released app's bundle ID, and the iPhone's and iPad's in every build.
    static let releasedIdentifier = "com.kinofin.Kinofin"
    /// What this app keeps its sign-ins and artwork under. The widget has a different bundle ID but uses the app's
    /// Keychain service to find saved sign-ins.
    public static let bundleIdentifier = isTestApp ? releasedIdentifier + ".debug" : releasedIdentifier
    #if os(macOS)
        /// Kinofin Dev, the Mac app a developer builds (project.yml), which stands beside the released one and must never
        /// open its data. So does anything else that runs this code, `swift test` included.
        public static let isTestApp = isTestApp(runningAs: Bundle.main.bundleIdentifier)

        static func isTestApp(runningAs identifier: String?) -> Bool { identifier != releasedIdentifier }
    #else
        /// Never: phones have data under today's names, Debug builds' included.
        public static let isTestApp = false
    #endif
    public static let logSubsystem = "com.kinofin"
    public static let urlScheme = "kinofin"
    public static let version =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    /// The client name Jellyfin shows in its dashboard and device list.
    public static let clientName = ClientName.mac.rawValue
    /// What a server sees as the User-Agent where it matters.
    public static let agent = "\(clientName)/\(version)"
    /// Where Send Feedback… and crash reports go: mail the person sends from their own account, never a server of ours.
    public static let supportEmail = "support@kinofin.com"
    public static let reportBugURL = URL(string: "https://github.com/adriandlam/kinofin/issues/new/choose")!
    /// Help in Settings and the Mac's menu bar. The site sends it on, so where it leads can change without an update.
    public static let helpURL = URL(string: "https://kinofin.com/help")!
    public static let sponsorURL = URL(string: "https://github.com/sponsors/adriandlam")!
    /// App Review Guideline 5.1.1 wants the policy within the app too, easy to find.
    public static let privacyURL = URL(string: "https://kinofin.com/privacy")!

    public static func acceptsURLScheme(_ scheme: String?) -> Bool {
        // The test app's own links, and those its shortcuts keep.
        let scheme = scheme?.lowercased()
        return scheme == urlScheme || isTestApp && scheme == urlScheme + ".debug"
    }
}
