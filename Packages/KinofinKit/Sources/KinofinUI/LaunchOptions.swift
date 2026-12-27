import Foundation

/// Launch arguments for measuring, read from the arguments domain (`-KinofinLibrary synthetic:1000`).
public struct LaunchOptions: Sendable {
    /// `-KinofinLibrary synthetic:<count>`: that many invented movies, no network, no keychain.
    public let syntheticCount: Int?
    /// `-KinofinScrollTest YES`: scroll the Movies grid down and back, print the frame report, quit.
    public let runsScrollTest: Bool

    /// No measuring: what tests and a plain launch get.
    public static let none = LaunchOptions(syntheticCount: nil, runsScrollTest: false)

    init(syntheticCount: Int?, runsScrollTest: Bool) {
        self.syntheticCount = syntheticCount
        self.runsScrollTest = runsScrollTest
    }

    public init(defaults: UserDefaults = .standard) {
        // Keep both UserDefaults keys so existing measurement commands still work.
        let library = defaults.string(forKey: "KinofinLibrary") ?? ""
        syntheticCount = library.hasPrefix("synthetic:") ? Int(library.dropFirst("synthetic:".count)) : nil
        runsScrollTest = defaults.bool(forKey: "KinofinScrollTest")
    }
}
