import Foundation
import Testing

@testable import KinofinKit

@Test func identifiers() throws {
    let project = try String(contentsOf: URL(filePath: #filePath).appending(path: "../../../../../project.yml").standardized, encoding: .utf8)
    // Each target ends at the next top-level key or its immediate child.
    let sections = project.split(separator: /\n(?=\S|  \S)/)
    // The Mac's test app adds a suffix to both, set in one place; the iPhone and iPad app has no such thing.
    for (name, suffix) in [("Kinofin", "$(KINOFIN_ID_SUFFIX)"), ("Kinofin-iOS", "")] {
        let app = try #require(sections.first { $0.hasPrefix("  \(name):\n    type: application\n") })
        let bundleID = "        PRODUCT_BUNDLE_IDENTIFIER: \(KinofinInfo.releasedIdentifier)\(suffix)"
        #expect(app.split(separator: "\n").contains { $0 == bundleID })
        let scheme = suffix.isEmpty ? KinofinInfo.urlScheme : "\"\(KinofinInfo.urlScheme)\(suffix)\""
        #expect(app.contains("CFBundleURLSchemes: [\(scheme)]\n"))
    }
}

/// Only the released app opens the released app's data: a test app, or these tests, must not reach its sign-ins,
/// downloads or pictures.
@Test func theTestAppKeepsItsDataToItself() {
    #expect(!KinofinInfo.isTestApp(runningAs: "com.kinofin.Kinofin"))
    #expect(KinofinInfo.isTestApp(runningAs: "com.kinofin.Kinofin.debug"))
    #expect(KinofinInfo.isTestApp(runningAs: nil))
    #expect(KinofinInfo.acceptsURLScheme("kinofin.debug"))
    #expect(CredentialStore.defaultService == "com.kinofin.Kinofin.debug")
    #expect(DiskImageCache.defaultDirectory.pathComponents.suffix(2) == ["com.kinofin.Kinofin.debug", "images"])
    for file in [AccountStore.defaultFile, HomeCache.defaultFile, DownloadStore.defaultRoot] {
        #expect(file.deletingLastPathComponent().lastPathComponent == "Kinofin Dev", "\(file.lastPathComponent)")
    }
}
