import CoreMedia
import CoreText
import Foundation
import MediaAccessibility

/// How text subtitles look once a style is chosen in Settings › Subtitles. None chosen follows System Settings ›
/// Accessibility › Captions, which AVPlayer does by itself. Image subtitles (PGS drawn by the app, DVD burned in by the
/// server) are pictures and can't be restyled.
public struct SubtitleStyle: Codable, Equatable, Sendable {
    public enum Size: String, Codable, CaseIterable, Sendable {
        case small, medium, large, extraLarge
        /// The text's height as a share of the picture's. Medium is the size AVPlayer draws at by default (about 1/32 of
        /// the picture's height, macOS 26), Large is that with System Settings' Large Text (1.5×).
        public var height: Double {
            switch self {
            case .small: 0.026
            case .medium: 0.031
            case .large: 0.047
            case .extraLarge: 0.062
            }
        }
        public var title: String {
            switch self {
            case .small: "Small"
            case .medium: "Medium"
            case .large: "Large"
            case .extraLarge: "Extra Large"
            }
        }
    }

    /// The colours System Settings › Captions offers.
    public enum TextColor: String, Codable, CaseIterable, Sendable {
        case white, yellow, cyan, green, magenta, red, blue, black
        public var rgb: [Double] {
            switch self {
            case .white: [1, 1, 1]
            case .yellow: [1, 1, 0]
            case .cyan: [0, 1, 1]
            case .green: [0, 1, 0]
            case .magenta: [1, 0, 1]
            case .red: [1, 0, 0]
            case .blue: [0, 0, 1]
            case .black: [0, 0, 0]
            }
        }
        public var title: String { rawValue.capitalized }
    }

    /// A black box behind the lines.
    public enum Background: String, Codable, CaseIterable, Sendable {
        case none, translucent, solid
        public var opacity: Double {
            switch self {
            case .none: 0
            case .translucent: 0.5
            case .solid: 1
            }
        }
        public var title: String {
            switch self {
            case .none: "None"
            case .translucent: "Translucent"
            case .solid: "Solid"
            }
        }
    }

    public enum Edge: String, Codable, CaseIterable, Sendable {
        case none, outline, dropShadow
        var markup: CFString {
            switch self {
            case .none: kCMTextMarkupCharacterEdgeStyle_None
            case .outline: kCMTextMarkupCharacterEdgeStyle_Uniform
            case .dropShadow: kCMTextMarkupCharacterEdgeStyle_DropShadow
            }
        }
        public var title: String {
            switch self {
            case .none: "None"
            case .outline: "Outline"
            case .dropShadow: "Drop Shadow"
            }
        }
    }

    /// System, Serif and Monospaced are generic families, which AVPlayer resolves through Media Accessibility (on
    /// macOS 26: SF, Iowan Old Style, SF Mono). There is no generic rounded family and AVPlayer takes a family name,
    /// which the system's own SF Rounded doesn't answer to (it came back Ultralight, 2026-12-05), so Rounded is the
    /// rounded face every Mac has.
    public enum Font: String, Codable, CaseIterable, Sendable {
        case system, rounded, serif, monospaced
        public var title: String { rawValue.capitalized }
        static let roundedFamily = "Arial Rounded MT Bold"

        /// The face AVPlayer draws this family in, for the app's own drawing and the preview.
        public func ctFont(size: CGFloat) -> CTFont {
            let style: MACaptionAppearanceFontStyle
            switch self {
            case .rounded: return CTFontCreateWithName("ArialRoundedMTBold" as CFString, size, nil)
            case .system: style = .default
            case .serif: style = .proportionalWithSerif
            case .monospaced: style = .monospacedWithSerif
            }
            var behavior = MACaptionAppearanceBehavior.useContentIfAvailable
            let descriptor = MACaptionAppearanceCopyFontDescriptorForStyle(.user, &behavior, style).takeRetainedValue()
            return CTFontCreateWithFontDescriptor(descriptor, size, nil)
        }

        var markup: (key: CFString, value: CFString) {
            switch self {
            case .system: (kCMTextMarkupAttribute_GenericFontFamilyName, kCMTextMarkupGenericFontName_Default)
            case .rounded: (kCMTextMarkupAttribute_FontFamilyName, Self.roundedFamily as CFString)
            case .serif: (kCMTextMarkupAttribute_GenericFontFamilyName, kCMTextMarkupGenericFontName_ProportionalSerif)
            case .monospaced:
                (kCMTextMarkupAttribute_GenericFontFamilyName, kCMTextMarkupGenericFontName_MonospaceSerif)
            }
        }
    }

    public var size: Size
    public var color: TextColor
    public var background: Background
    public var edge: Edge
    public var font: Font

    public init(
        size: Size = .medium, color: TextColor = .white, background: Background = .translucent, edge: Edge = .none,
        font: Font = .system
    ) {
        (self.size, self.color, self.background, self.edge, self.font) = (size, color, background, edge, font)
    }

    public init?(data: Data?) {
        guard let data, let style = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        self = style
    }

    public var data: Data? { try? JSONEncoder().encode(self) }

    /// An iPhone or iPad is held closer than a Mac's screen is, but its picture is much smaller: its lines are this much
    /// larger. Medium is then 4.2% of the picture's height, by AVPlayer's own default there (4.5%, iOS 26).
    public static let touchScale = 1.35

    /// For `AVTextStyleRule`: every part is set, the character background cleared, so no part of the system's style
    /// mixes in wherever video may override it.
    public func textMarkupAttributes(scale: Double = 1) -> [String: Any] {
        [
            kCMTextMarkupAttribute_ForegroundColorARGB as String: [1] + color.rgb,
            kCMTextMarkupAttribute_BackgroundColorARGB as String: [background.opacity, 0, 0, 0],
            kCMTextMarkupAttribute_CharacterBackgroundColorARGB as String: [0.0, 0, 0, 0],
            kCMTextMarkupAttribute_BaseFontSizePercentageRelativeToVideoHeight as String: size.height * 100 * scale,
            kCMTextMarkupAttribute_CharacterEdgeStyle as String: edge.markup as String,
            font.markup.key as String: font.markup.value as String,
        ]
    }

    /// The system's caption style in Kinofin's choices: where Custom starts, and what the pane shows while it follows.
    public static func system() -> SubtitleStyle {
        let domain = MACaptionAppearanceDomain.user
        var behavior = MACaptionAppearanceBehavior.useContentIfAvailable
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let color = MACaptionAppearanceCopyForegroundColor(domain, &behavior).takeRetainedValue()
        let rgb =
            color.converted(to: srgb, intent: .defaultIntent, options: nil)?.components?.prefix(3).map(Double.init) ?? [
                1, 1, 1,
            ]
        return SubtitleStyle(
            foreground: Array(rgb), box: MACaptionAppearanceGetWindowOpacity(domain, &behavior),
            characterBox: MACaptionAppearanceGetBackgroundOpacity(domain, &behavior),
            relativeSize: MACaptionAppearanceGetRelativeCharacterSize(domain, &behavior),
            edge: MACaptionAppearanceGetTextEdgeStyle(domain, &behavior),
            font: MACaptionAppearanceCopyFontDescriptorForStyle(domain, &behavior, .default).takeRetainedValue())
    }

    /// The nearest choices to a caption style: its text colour (sRGB), the box's and the characters' background
    /// opacity, its size against the default, its edge and its font.
    public init(
        foreground: [Double], box: Double, characterBox: Double, relativeSize: Double,
        edge: MACaptionAppearanceTextEdgeStyle,
        font: CTFontDescriptor
    ) {
        func distance(_ a: [Double], _ b: [Double]) -> Double { zip(a, b).map { ($0 - $1) * ($0 - $1) }.reduce(0, +) }
        color = TextColor.allCases.min { distance($0.rgb, foreground) < distance($1.rgb, foreground) }!
        let opacity = max(box, characterBox)
        background = Background.allCases.min { abs($0.opacity - opacity) < abs($1.opacity - opacity) }!
        let height = Size.medium.height * relativeSize
        size = Size.allCases.min { abs($0.height - height) < abs($1.height - height) }!
        switch edge {
        case .none, .undefined: self.edge = .none
        case .uniform: self.edge = .outline
        default: self.edge = .dropShadow
        }
        let face = CTFontCreateWithFontDescriptor(font, 20, nil)
        let traits = CTFontGetSymbolicTraits(face)
        let serifs: [CTFontStylisticClass] = [
            .classOldStyleSerifs, .classTransitionalSerifs, .classModernSerifs, .classClarendonSerifs, .classSlabSerifs,
            .classFreeformSerifs,
        ]
        if traits.contains(.traitMonoSpace) {
            self.font = .monospaced
        } else if (CTFontCopyFamilyName(face) as String).localizedCaseInsensitiveContains("rounded") {
            self.font = .rounded
        } else if serifs.contains(
            CTFontStylisticClass(rawValue: traits.rawValue & CTFontSymbolicTraits.classMaskTrait.rawValue))
        {
            self.font = .serif
        } else {
            self.font = .system
        }
    }
}
