import Foundation
import Testing

@testable import KinofinModels

/// The third-party notices both apps show (Settings › About Kinofin on the iPhone, the Help menu on the Mac).
@Suite struct AcknowledgementsTests {
    private let all = Acknowledgements.all

    @Test func everyLibraryHasALicenceAndALinkToItsText() {
        #expect(all.count == 38)
        #expect(Set(all.map(\.name)).count == all.count)
        for entry in all {
            #expect(!entry.license.isEmpty, "\(entry.name)")
            #expect(entry.url.scheme == "https" && entry.url.host() != nil, "\(entry.name)")
        }
    }

    /// Sparkle, and the copyleft and notice-required libraries MPVKit's LGPL product links; dropping one drops a notice the
    /// licence asks for.
    @Test func theLibrariesTheAppLinksAreListed() {
        let names = Set(all.map(\.name))
        for name in [
            "MPVKit", "mpv (libmpv)", "FFmpeg", "libplacebo", "GnuTLS", "GMP", "MoltenVK", "OpenSSL",
            "Mozilla CA certificates", "Sparkle",
        ] {
            #expect(names.contains(name), "\(name)")
        }
    }

    /// A link to a branch shows whatever the licence file says today, not what the build came under. Three stay on
    /// one because the build they come from names no version (see `Acknowledgements.all`).
    @Test func linksNameAVersionExceptTheThreeThatCannot() {
        let moving = all.filter { $0.url.path().contains("/master/") || $0.url.path().contains("/main/") }.map(\.name)
        #expect(moving == ["libunistring", "Rust standard library", "uavs3d"])
    }

    /// MPL-1.1 alone can't be combined with GPL-3.0 code; uchardet's files offer the GPL and the LGPL as well.
    @Test func uchardetIsListedWithAllThreeOfItsLicences() {
        #expect(all.first { $0.name == "uchardet" }?.license == "MPL-1.1 or GPL-2.0-or-later or LGPL-2.1-or-later")
    }
}
