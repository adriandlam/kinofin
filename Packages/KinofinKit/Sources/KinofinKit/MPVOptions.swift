import CoreText
import Foundation

/// Kinofin's subtitle look in mpv's option names, with values from mpv 0.42's manual. For the iPhone's and iPad's
/// Picture in Picture: everywhere else the app draws mpv's text itself.
public enum MPVOptions {
    /// Applied with mpv_set_property_string in this order; ASS keeps its own style (sub-ass-override stays "scale").
    /// Every option is set each time, so nothing of an earlier style lingers.
    public static func subtitles(_ style: SubtitleStyle) -> [(name: String, value: String)] {
        let box = style.background != .none
        let shadow = !box && style.edge == .dropShadow
        let rgb = style.color.rgb.map { "\($0)" }.joined(separator: "/")
        return [
            ("sub-font", fontFamily(style.font)),
            // mpv's size is in pixels of a 720-line picture; with sub-scale-with-window=no it follows the picture. It is
            // a face's ascent and descent, 1.17 times the em that AVPlayer and the app size by (measured in capitals).
            ("sub-font-size", String(Int((style.size.height * SubtitleStyle.touchScale * 1.17 * 720).rounded()))),
            ("sub-color", "\(rgb)/1.0"),
            ("sub-border-style", box ? "background-box" : "outline-and-shadow"),
            // In background-box mode sub-back-color paints the box and the shadow offset is its margin, so a box
            // leaves no way to draw a shadow: the box wins.
            ("sub-back-color", "0.0/0.0/0.0/\(box ? style.background.opacity : shadow ? 0.9 : 0.0)"),
            ("sub-shadow-offset", box ? "4" : shadow ? "2" : "0"),
            ("sub-outline-size", style.edge == .outline ? "1.65" : "0"),
            ("sub-outline-color", "0.0/0.0/0.0/1.0"),
        ]
    }

    /// A family name libass's CoreText provider resolves; the system face's hidden name never is.
    public static func fontFamily(_ font: SubtitleStyle.Font) -> String {
        if font == .rounded { return SubtitleStyle.Font.roundedFamily }
        let family = CTFontCopyFamilyName(font.ctFont(size: 20)) as String
        guard family.hasPrefix(".") else { return family }
        // The system's monospaced face is hidden as well; Menlo is the monospaced face every Mac has.
        return font == .monospaced ? "Menlo" : "Helvetica Neue"
    }
}

/// One entry of mpv's `track-list`.
public struct MPVTrack: Decodable, Equatable, Sendable {
    public let id: Int
    /// "video", "audio" or "sub"; ids count separately for each.
    public let type: String
    public let ffIndex: Int?
    public let lang: String?
    public let external: Bool?
    public let externalFilename: String?

    enum CodingKeys: String, CodingKey {
        case id, type, lang, external
        case ffIndex = "ff-index"
        case externalFilename = "external-filename"
    }
}

extension MPVTrack {
    /// mpv's id for Jellyfin's stream `index`: an embedded one by ff-index, a sidecar by the URL it was added from
    /// (compared with both `url.absoluteString` and, for a file URL, `url.path`, since mpv may store either).
    public static func id(for index: Int, type: String, sidecars: [Int: URL], in tracks: [MPVTrack]) -> Int? {
        let ofType = tracks.filter { $0.type == type }
        if let url = sidecars[index] {
            let names = [url.absoluteString] + (url.isFileURL ? [url.path] : [])
            return ofType.first { $0.externalFilename.map(names.contains) ?? false }?.id
        }
        // An external file's ff-index counts within that file, so only embedded tracks match Jellyfin's index.
        return ofType.first { $0.isEmbedded && $0.ffIndex == index }?.id
    }

    private var isEmbedded: Bool { external != true && externalFilename == nil }

    public static func audioID(for index: Int, streams: [MediaStream], in tracks: [MPVTrack]) -> Int? {
        let listed = AudioTrackMatch.embeddedStreams(streams)
        return embeddedID(for: index, type: "audio", listed: listed, streams: streams, in: tracks)
    }

    /// A subtitle added as its own file by its URL, else the one inside the file, found as audio is.
    public static func subtitleID(for index: Int, streams: [MediaStream], sidecars: [Int: URL], in tracks: [MPVTrack]) -> Int? {
        if sidecars[index] != nil { return id(for: index, type: "sub", sidecars: sidecars, in: tracks) }
        let listed = streams.filter { $0.type == .subtitle && $0.isExternal != true }
        return embeddedID(for: index, type: "sub", listed: listed, streams: streams, in: tracks)
    }

    /// By ff-index, else by place among the server's `listed` tracks of that type, else by language.
    private static func embeddedID(
        for index: Int, type: String, listed: [MediaStream], streams: [MediaStream], in tracks: [MPVTrack]
    ) -> Int? {
        let embedded = tracks.filter { $0.type == type && $0.isEmbedded }
        // Jellyfin numbers the files beside a video before the file's own tracks, and ff-index counts only inside the
        // file: with one .srt there, English played the commentary. Only what is numbered first counts: a download marks
        // the text tracks it saved as external too, and those keep their place in the file.
        let first = streams.filter { $0.isExternal != true }.map(\.index).min() ?? 0
        let beside = streams.count { $0.isExternal == true && $0.index < first }
        if let exact = embedded.first(where: { $0.ffIndex == index - beside }) { return exact.id }
        guard let position = listed.firstIndex(where: { $0.index == index }) else { return nil }
        if embedded.indices.contains(position) { return embedded[position].id }
        return AudioTrackMatch.languageIndex(listed[position].language, in: embedded.map(\.lang)).map { embedded[$0].id }
    }
}
