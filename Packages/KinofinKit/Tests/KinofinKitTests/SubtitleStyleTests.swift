import CoreMedia
import CoreText
import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

/// Nothing chosen follows the system; a chosen style is kept whole.
@Test func subtitleStyleIsRemembered() throws {
    let defaults = try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)"))
    let prefs = Preferences(defaults: defaults)
    #expect(prefs.subtitleStyle == nil)
    let style = SubtitleStyle(size: .large, color: .yellow, background: .solid, edge: .outline, font: .serif)
    prefs.subtitleStyle = style
    #expect(prefs.subtitleStyle == style)
    #expect(SubtitleStyle(data: defaults.data(forKey: Preferences.Key.subtitleStyle.rawValue)) == style)
    prefs.subtitleStyle = nil
    #expect(prefs.subtitleStyle == nil)
}

/// What AVPlayer is told: every part of the look, so nothing of the system's style shows through where video may
/// set it.
@Test func subtitleStyleBecomesTextMarkup() {
    func key(_ name: CFString) -> String { name as String }
    let a = SubtitleStyle(size: .large, color: .yellow, background: .translucent, edge: .outline, font: .serif)
        .textMarkupAttributes()
    #expect(a[key(kCMTextMarkupAttribute_ForegroundColorARGB)] as? [Double] == [1, 1, 1, 0])
    #expect(a[key(kCMTextMarkupAttribute_BackgroundColorARGB)] as? [Double] == [0.5, 0, 0, 0])
    #expect(a[key(kCMTextMarkupAttribute_CharacterBackgroundColorARGB)] as? [Double] == [0, 0, 0, 0])
    #expect(a[key(kCMTextMarkupAttribute_BaseFontSizePercentageRelativeToVideoHeight)] as? Double == 0.047 * 100)
    #expect(
        a[key(kCMTextMarkupAttribute_CharacterEdgeStyle)] as? String == kCMTextMarkupCharacterEdgeStyle_Uniform
            as String)
    #expect(
        a[key(kCMTextMarkupAttribute_GenericFontFamilyName)] as? String
            == kCMTextMarkupGenericFontName_ProportionalSerif as String)
    let rounded = SubtitleStyle(font: .rounded).textMarkupAttributes()
    #expect(rounded[key(kCMTextMarkupAttribute_FontFamilyName)] as? String == "Arial Rounded MT Bold")
    #expect(rounded[key(kCMTextMarkupAttribute_GenericFontFamilyName)] == nil)
    let plain = SubtitleStyle(background: SubtitleStyle.Background.none, edge: .dropShadow).textMarkupAttributes()
    #expect(plain[key(kCMTextMarkupAttribute_BackgroundColorARGB)] as? [Double] == [0, 0, 0, 0])
    #expect(
        plain[key(kCMTextMarkupAttribute_CharacterEdgeStyle)] as? String == kCMTextMarkupCharacterEdgeStyle_DropShadow
            as String)
}

/// Custom starts from the system's caption style, each part taken to the nearest choice Kinofin offers.
@Test func theSystemStyleMapsToTheNearestChoices() {
    let menlo = CTFontDescriptorCreateWithNameAndSize("Menlo-Bold" as CFString, 20)
    let classic = SubtitleStyle(
        foreground: [1, 0.95, 0.1], box: 0, characterBox: 1, relativeSize: 1.5, edge: .undefined, font: menlo)
    #expect(
        classic == SubtitleStyle(size: .large, color: .yellow, background: .solid, edge: .none, font: .monospaced))
    let system = CTFontDescriptorCreateWithNameAndSize(".AppleSystemUIFontMedium" as CFString, 20)
    let standard = SubtitleStyle(
        foreground: [1, 1, 1], box: 0.5, characterBox: 0, relativeSize: 1, edge: .dropShadow, font: system)
    #expect(
        standard
            == SubtitleStyle(size: .medium, color: .white, background: .translucent, edge: .dropShadow, font: .system))
    let iowan = CTFontDescriptorCreateWithNameAndSize("IowanOldStyle-Bold" as CFString, 20)
    #expect(
        SubtitleStyle(
            foreground: [0, 0.9, 0.9], box: 0, characterBox: 0, relativeSize: 0.75, edge: .uniform, font: iowan)
            == SubtitleStyle(size: .small, color: .cyan, background: .none, edge: .outline, font: .serif))
    // Whatever this Mac is set to reads as one of the choices.
    _ = SubtitleStyle.system()
}

/// Medium is the size AVPlayer draws the system's default style at, about 1/32 of the picture's height, so Custom
/// starts where the lines already were; Large is System Settings' Large Text (1.5×). Measured on macOS 26: 25 px on an
/// 804 px picture, 33 on 1080 (CMBaseFontSizePercentage 3.1%, 4.66% with Large Text).
@Test func mediumIsTheSystemsOwnSize() {
    #expect(abs(SubtitleStyle.Size.medium.height - 0.031) < 0.0005)
    #expect(abs(SubtitleStyle.Size.large.height - 0.0466) < 0.0005)
    let font = CTFontDescriptorCreateWithNameAndSize(".AppleSystemUIFontMedium" as CFString, 20)
    for (relative, size) in [(1.0, SubtitleStyle.Size.medium), (1.5, .large), (2, .extraLarge), (0.8, .small)] {
        let style = SubtitleStyle(
            foreground: [1, 1, 1], box: 0.5, characterBox: 0, relativeSize: relative, edge: .none, font: font)
        #expect(style.size == size, "\(relative)")
    }
}

/// Every font the pane offers draws in its own face, not a fallback.
@Test func everySubtitleFontResolves() {
    let names = SubtitleStyle.Font.allCases.map { CTFontCopyFamilyName($0.ctFont(size: 20)) as String }
    #expect(Set(names).count == SubtitleStyle.Font.allCases.count, "\(names)")
    #expect(names[SubtitleStyle.Font.allCases.firstIndex(of: .rounded)!] == "Arial Rounded MT Bold")
}
