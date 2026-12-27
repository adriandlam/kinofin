import KinofinKit

public struct NowPlayingTrackRow: Equatable, Identifiable, Sendable {
    public let index: Int?
    public let label: String
    public let selected: Bool
    public var id: Int { index ?? -1 }
}

public struct NowPlayingTrackColumn: Equatable, Sendable {
    public let title: String
    public let rows: [NowPlayingTrackRow]
    public let hiddenCount: Int
    public let subtitle: Bool

    public static func make(
        streams: [MediaStream], subtitle: Bool, selected: Int?, preferredLanguages: [String], expanded: Bool
    ) -> Self {
        let tracks = streams.filter { $0.type == (subtitle ? .subtitle : .audio) }
        let all = (subtitle ? [NowPlayingTrackRow(index: nil, label: "Off", selected: selected == nil || selected == -1)] : [])
            + tracks.map { NowPlayingTrackRow(index: $0.index, label: TrackLabels.label($0, among: tracks), selected: $0.index == selected) }
        let rows: [NowPlayingTrackRow]
        if subtitle && all.count > 6 && !expanded {
            let preferred = Set(preferredLanguages.map { TrackLabels.language($0) })
            let wanted = Set(tracks.filter { preferred.contains(TrackLabels.language($0.language)) }.map(\.index))
            let priority = all.filter { $0.index == nil || $0.selected }
                + all.filter { $0.index != nil && !$0.selected && wanted.contains($0.id) }
            let visible = Set(priority.prefix(5).map(\.id))
            rows = all.filter { visible.contains($0.id) }
        } else { rows = all }
        return Self(title: subtitle ? "Subtitles" : "Audio", rows: rows, hiddenCount: all.count - rows.count, subtitle: subtitle)
    }
}

public struct NowPlayingTracks: Equatable, Sendable {
    public let subtitles: NowPlayingTrackColumn?
    public let audio: NowPlayingTrackColumn?
    public var available: Bool { subtitles != nil || audio != nil }
    /// The sheet's title: only what it holds.
    public var title: String { subtitles == nil ? "Audio" : audio == nil ? "Subtitles" : "Subtitles and Audio" }

    public init(
        streams: [MediaStream], controls: Set<TargetControl>, audioIndex: Int?, subtitleIndex: Int?,
        preferredLanguages: [String], expanded: Bool = false
    ) {
        subtitles = controls.contains(.subtitle) ? .make(streams: streams, subtitle: true, selected: subtitleIndex,
            preferredLanguages: preferredLanguages, expanded: expanded) : nil
        audio = controls.contains(.audio) ? .make(streams: streams, subtitle: false, selected: audioIndex,
            preferredLanguages: preferredLanguages, expanded: true) : nil
    }
}
