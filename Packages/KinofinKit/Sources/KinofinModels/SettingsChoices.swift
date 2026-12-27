import Foundation
import KinofinKit

/// What each of Settings' rows offers and how it reads, the same on the Mac and the phone. Both store them in the same
/// preferences.
public enum SettingsChoices {
    // MARK: General

    /// Poster widths, Small to Large, in the Mac's points.
    public static let posterSizes: ClosedRange<Double> = 124...172
    public static let posterStep = 24.0

    public static func posterSizeTitle(_ size: Double) -> String {
        size < 136 ? "Small" : size < 160 ? "Medium" : "Large"
    }

    /// Each size the slider stops at, with its name: what a menu lists.
    public static var namedPosterSizes: [(name: String, size: Double)] {
        stride(from: posterSizes.lowerBound, through: posterSizes.upperBound, by: posterStep).map { (posterSizeTitle($0), $0) }
    }

    /// The phone's grids: Medium is the three columns they had; Small fits four, Large two.
    public static func phoneColumns(_ size: Double) -> Int {
        size < 136 ? 4 : size < 160 ? 3 : 2
    }

    // MARK: Playback

    /// Settings › Playback › Quality's limits, in Mbps, under Original.
    public static let bitrates = [40, 20, 12, 8, 4]

    public static func qualityTitle(_ stored: Int) -> String {
        let quality = Quality(stored: stored)
        switch quality {
        case .original: return "Original"
        case .limit(let bits): return KeepUpOffer.bitrateLabel(bits)
        }
    }


    public static let countdowns = [5, 8, 10, 15, 20]
    public static let resumeRewinds = [0, 3, 5, 10, 15, 30]
    public static let seekSteps = [5, 10, 15, 30]
    public static let bigSeekSteps = [10, 20, 30, 60]

    /// "8 seconds"; going back none on resume is "Don’t Go Back".
    public static func seconds(_ n: Int) -> String { n == 0 ? "Don’t Go Back" : "\(n) seconds" }

    // MARK: Languages

    /// The languages a library holds most, by codes every Jellyfin knows. A server may write another for the same
    /// language on its tracks: `TrackLabels.languageCode` compares them.
    public static let languageCodes = [
        "eng", "fre", "ger", "spa", "ita", "por", "dut", "swe", "nor", "dan", "fin", "pol", "rus", "jpn", "kor", "chi",
        "hin", "ara", "tur", "heb", "cze", "ukr", "gre", "hun", "rum", "tha", "vie", "ind", "bul", "hrv", "srp", "slo",
        "cat", "may", "per", "tam", "tel", "slv", "est", "lav", "lit", "ice", "bos", "mac", "alb", "ben", "mal", "kan",
        "mar", "urd",
    ]

    /// The codes a picker offers, in the order their names read. `chosen` takes the place of the listed code for its
    /// language: picking a track stores the code its server wrote ("deu").
    public static func sortedLanguageCodes(with chosen: String) -> [String] {
        let code = TrackLabels.languageCode(chosen)
        return (languageCodes.filter { TrackLabels.languageCode($0) != code } + (chosen.isEmpty ? [] : [chosen]))
            .sorted { TrackLabels.language($0) < TrackLabels.language($1) }
    }

    /// "Original" for the audio, "Same as Audio" for subtitles, else the language's name.
    public static func languageTitle(_ code: String, none: String) -> String { code.isEmpty ? none : TrackLabels.language(code) }

    /// Your language is the audio's: with Original there is none to compare with.
    /// `titleCase`: iOS's, whose settings rows are title case as its others are; the Mac's are sentence case.
    public static func onlyForeignTitle(audio: String, titleCase: Bool = false) -> String {
        if titleCase {
            return "Only for Foreign Audio"
        }
        return audio.isEmpty ? "Only when the audio is in another language" : "Only when the audio isn’t in \(TrackLabels.language(audio))"
    }

    public static let subtitlesFooter = "Lines spoken in another language are subtitled either way. A track you pick while watching becomes the default here."

    /// Under Night Audio and Volume Boost, on every device.
    public static let audioLimits = "HDR titles and those the server converts don’t change."

    // MARK: Subtitles

    public static let pictureSubtitlesFooter = "Blu-ray and DVD subtitles are pictures, so they keep their own look."
    public static let previewLine = "Keep the lamp lit until I’m back."

    /// `saved` with one part changed: Custom from the system's style when nothing was saved yet.
    public static func change(_ saved: SubtitleStyle?, system: SubtitleStyle, _ edit: (inout SubtitleStyle) -> Void) -> SubtitleStyle {
        var style = saved ?? system
        edit(&style)
        return style
    }
}

/// A subtitle line as it's drawn in a chosen style: the text's height as a share of the picture's, its colour and box
/// (alpha, red, green, blue, as Core Media writes them), its edge and its face.
public struct SubtitleLook: Equatable, Sendable {
    public var size: Double
    public var color: [Double]
    public var background: [Double]
    public var outlined: Bool
    public var shadowed: Bool
    public var font: SubtitleStyle.Font

    public init(_ style: SubtitleStyle) {
        size = style.size.height
        color = [1] + style.color.rgb
        background = [style.background.opacity, 0, 0, 0]
        (outlined, shadowed) = (style.edge == .outline, style.edge == .dropShadow)
        font = style.font
    }

    /// The text's height in points on a picture `height` tall; never under 13, where a line stops being read.
    public func points(pictureHeight height: Double) -> Double { max(height * size, 13) }

    /// The same on an iPhone or iPad, held closer than a Mac's screen is but with a much smaller picture: drawn larger,
    /// and each size has its own least height, so on a portrait picture the sizes stay apart and Extra Large is never
    /// smaller than an untouched style (owner, 2026-12-18: subtitles too small at Extra Large).
    public static func touchPoints(size: Double, pictureHeight: Double, custom: Bool) -> Double {
        let least: Double =
            switch size {
            case ..<0.029: 14
            case ..<0.039: 18
            case ..<0.055: 23
            default: 28
            }
        return max(pictureHeight * size * SubtitleStyle.touchScale, custom ? least : max(least, 18))
    }
}
