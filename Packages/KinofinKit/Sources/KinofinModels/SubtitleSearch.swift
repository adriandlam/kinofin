import Foundation
import KinofinKit
import Observation

@MainActor @Observable public final class SubtitleSearch {
    public static let title = "Search for Subtitles"
    public static let menuTitle = title + "…"

    public var language: String {
        didSet {
            guard oldValue != language else { return }
            results = []
            message = nil
            error = nil
            // Its answer can take a minute, and nobody waits for it now.
            if searching != nil { (searching, working) = (nil, false) }
        }
    }
    @ObservationIgnored private var searching: UUID?
    public private(set) var results: [RemoteSubtitle]
    public private(set) var working = false
    public private(set) var message: String?
    public private(set) var error: String?

    public init(language: String? = Preferences.shared.subtitleLanguage, results: [RemoteSubtitle] = []) {
        self.language = language ?? "eng"
        self.results = results
    }

    public func search(using fetch: (String) async throws -> [RemoteSubtitle]) async {
        guard !working else { return }
        working = true
        message = nil
        error = nil
        let ticket = UUID()
        searching = ticket
        defer { if searching == ticket { (searching, working) = (nil, false) } }
        do {
            let found = try await fetch(language)
            guard searching == ticket else { return }
            results = found
            if results.isEmpty { message = "No subtitles found." }
        } catch {
            guard searching == ticket else { return }
            results = []
            self.error = "Couldn’t search for subtitles. Check the server’s subtitle providers and try again."
        }
    }

    public func download(_ subtitle: RemoteSubtitle, using save: (RemoteSubtitle) async throws -> Void) async -> Bool {
        guard !working else { return false }
        working = true
        error = nil
        defer { working = false }
        do {
            try await save(subtitle)
            return true
        } catch is NotAddedYet {
            error = "The server hasn’t added these subtitles yet. Open this title again later, or try another result."
            return false
        } catch {
            self.error = "Couldn’t download these subtitles. Try again."
            return false
        }
    }

    public static func resultTitle(_ subtitle: RemoteSubtitle) -> String { subtitle.name ?? "Subtitles" }
    public static func facts(_ subtitle: RemoteSubtitle) -> CaptionFacts {
        CaptionFacts([
            subtitle.providerName, subtitle.format?.uppercased(), subtitle.isHashMatch == true ? "Exact match" : nil,
        ])
    }

    /// The server took the request, and its library still doesn't list the file.
    struct NotAddedYet: Error {}

    /// The server answers before the file is in its library, and the same way when its subtitle provider failed: the
    /// title is read again, about once a second for 20 seconds, until this source has one more outside subtitle. `wanted`
    /// turns false when nobody is there to see it: the player was closed.
    public static func addedTrack(
        _ subtitle: RemoteSubtitle, client: JellyfinClient, copy: PlayableCopy, streams: [MediaStream],
        sleep: @Sendable (Duration) async throws -> Void, while wanted: () -> Bool
    ) async throws -> (streams: [MediaStream], index: Int) {
        func listed() async -> [MediaStream]? {
            try? await client.item(id: copy.itemID).mediaSources?.first { $0.id == copy.source.id }?.mediaStreams
        }
        func outside(_ streams: [MediaStream]) -> [MediaStream] {
            streams.filter { $0.type == .subtitle && $0.isExternal == true }
        }
        // Told apart by what they are: one more outside file moves every number.
        func same(_ one: MediaStream, _ other: MediaStream) -> Bool {
            one.language == other.language && one.title == other.title && one.codec == other.codec
                && one.isForced == other.isForced && one.isHearingImpaired == other.isHearingImpaired
        }
        // As the server lists them now: a file asked for earlier may have come since the title opened.
        let before = outside(await listed() ?? streams)
        try await client.downloadSubtitle(itemID: copy.itemID, subtitleID: subtitle.id)
        for _ in 0..<20 {
            if let now = await listed(),
                case .insert(_, let track, _)? = outside(now).difference(from: before, by: same).insertions.first
            {
                return (now, track.index)
            }
            try await sleep(.seconds(1))
            guard wanted() else { throw CancellationError() }
        }
        throw NotAddedYet()
    }

    /// Where a track picked before `added` came is now. The server numbers outside files before the file's own tracks,
    /// so counted from the end the others are where they were.
    package static func moved(
        _ index: Int?, from streams: [MediaStream], by added: (streams: [MediaStream], index: Int)
    ) -> Int? {
        let others = added.streams.reversed().filter { $0.index != added.index }
        return zip(streams.reversed(), others).first { $0.0.index == index }?.1.index
    }
}
