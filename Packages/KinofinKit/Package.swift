// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "KinofinKit",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [
        .library(name: "KinofinKit", targets: ["KinofinKit"]),
        .library(name: "KinofinModels", targets: ["KinofinModels"]),
        .library(name: "KinofinUI", targets: ["KinofinUI"]),
        .library(name: "KinofinMPV", targets: ["KinofinMPV"]),
        .library(name: "KinofinTouch", targets: ["KinofinTouch"]),
        .library(name: "KinofinWidgetsKit", targets: ["KinofinWidgetsKit"]),
    ],
    dependencies: [
        // LGPL product only, never MPVKit-GPL (MPVEngineTests.buildIsLGPL checks). Pinned exactly.
        .package(url: "https://github.com/mpvkit/MPVKit.git", exact: "1.1.1")
    ],
    targets: [
        // Non-UI: API client, models, merging, playback decisions. No SwiftUI/AppKit imports.
        .target(name: "KinofinKit"),
        .testTarget(name: "KinofinKitTests", dependencies: ["KinofinKit", "KinofinTestSupport"]),
        .target(name: "KinofinModels", dependencies: ["KinofinKit"]),
        .testTarget(name: "KinofinModelsTests", dependencies: ["KinofinModels", "KinofinTestSupport"]),
        // Views. Lives in the package so `swift test` can render them without launching the app.
        .target(name: "KinofinUI", dependencies: ["KinofinKit", "KinofinModels"]),
        // iPhone and iPad views. Files are wrapped in #if os(iOS) so the Mac's `swift test` still builds the package.
        .target(name: "KinofinTouch", dependencies: ["KinofinKit", "KinofinModels", "KinofinWidgetsKit"]),
        .target(name: "KinofinWidgetsKit", dependencies: ["KinofinKit", "KinofinModels"]),
        .testTarget(name: "KinofinUITests", dependencies: ["KinofinUI", "KinofinTestSupport"]),
        // The libmpv engine, shared by the Mac and local-file playback on iOS.
        // cacert.pem: Mozilla's root certificates as curl.se publishes them (MPL-2.0), for mpv on iOS. Replace the file to
        // update it; its header carries the date.
        .target(
            name: "KinofinMPV", dependencies: ["KinofinModels", .product(name: "MPVKit", package: "MPVKit")],
            resources: [.copy("cacert.pem")]),
        // MPVKit is listed directly so the tests can `import Libavcodec`.
        .testTarget(
            name: "KinofinMPVTests",
            dependencies: ["KinofinMPV", "KinofinModels", "KinofinTestSupport", .product(name: "MPVKit", package: "MPVKit")]),
        // Fixtures and helpers shared by the test targets. Not a product: the app never links it. KinofinModels is for
        // FakeEngine, the one stand-in engine both player models' tests run on.
        .target(name: "KinofinTestSupport", dependencies: ["KinofinKit", "KinofinModels"], resources: [.copy("Fixtures")]),
    ]
)
