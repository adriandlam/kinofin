import CoreGraphics
import Foundation
import ImageIO
import KinofinKit
import Observation

/// What a title shows beyond its picture, fetched once it plays: chapters, scene thumbnails and picture subtitles.
@MainActor @Observable package final class PlayerExtras {
    /// Every chapter by name, for the Chapters menu and the scrub preview.
    package var chapters: [(start: Double, name: String)] = [] { didSet { follow(time) } }
    /// The timeline's marks, and what Previous and Next Chapter step through: none at the title's own start.
    package var chapterStarts: [Double] { chapters.map(\.start).filter { $0 > 1 } }
    /// The chapter playing, set only as it changes: a menu that read the clock would be made over while it stood open.
    package private(set) var currentChapter: Int?
    @ObservationIgnored private var time = 0.0

    /// Where the title is now. Half a second early counts: a chapter picked while paused can land just before it.
    package func follow(_ time: Double) {
        self.time = time
        let now = chapters.lastIndex { $0.start <= time + 0.5 }
        if now != currentChapter { currentChapter = now }
    }
    /// The scene thumbnails the timeline shows, when the server made them.
    package private(set) var trickplay: Trickplay?
    /// Their sheets as they come in, by number.
    package private(set) var sheets: [Int: CGImage] = [:]
    /// The chosen subtitles when they're PGS: decoded here and drawn over the video, never burned in.
    package var pgs: [PGSDisplaySet] = [] { didSet { drawnPGS = nil } }
    /// The track `pgs` is of, once it has come from the server.
    @ObservationIgnored private var drawnPGS: MediaStream?

    /// The PGS track to draw now, if any.
    @ObservationIgnored package var pgsTrack: () -> MediaStream? = { nil }
    /// The text track to draw now, if any: what Apple's player can't show of a file it plays as it is.
    @ObservationIgnored package var text: () -> MediaStream? = { nil }
    /// Text tracks inside the file that Apple's player doesn't list as the server does.
    @ObservationIgnored private var unlisted: Set<Int> = []
    /// The track didn't load: the player unticks it, so nothing claims subtitles that aren't there.
    @ObservationIgnored package var pgsFailed: () -> Void = {}

    /// Another once the server is found at another address.
    @ObservationIgnored package var client: JellyfinClient
    private let copy: PlayableCopy
    private let subtitles: TextSubtitles
    @ObservationIgnored private var loads: [Task<Void, Never>] = []
    @ObservationIgnored private var sheetLoads: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var nearest = 0
    @ObservationIgnored private var pgsLoad: Task<Void, Never>?

    package init(client: JellyfinClient, copy: PlayableCopy, subtitles: TextSubtitles = TextSubtitles()) {
        (self.client, self.copy, self.subtitles) = (client, copy, subtitles)
    }

    /// Chapters (and the segments they name) and the thumbnails' layout; a timeline without them is fine if this fails.
    /// `item`: the title as it was opened. Its server has just sent all of that with it, and was asked for the whole
    /// title once more at every start. `segments`: the question for the server's own, which the names stand in for.
    package func load(
        for session: PlaybackSession, of item: BaseItem? = nil, after segments: Task<Void, Never>? = nil
    ) {
        loads.append(
            Task { [weak self, weak session, client, copy] in
                var found = item.flatMap {
                    $0.previews != nil && $0.id == copy.itemID && $0.serverID == copy.serverID ? $0 : nil
                }
                if found == nil { found = try? await client.item(id: copy.itemID) }
                guard let found, !Task.isCancelled else { return }
                self?.chapters = PlayerPolicy.chapters(found.chapters ?? [])
                self?.trickplay = found.previews?.copy(PlayerPolicy.sourceID(copy))
                await segments?.value
                if !Task.isCancelled { session?.useNamedSegments(for: found) }
            })
    }

    /// Fetches a sheet of scene thumbnails, the first time the timeline reaches it, and lets go of those a drag has
    /// passed. A sheet is 1 MB: with seven on their way the scene under the finger took 3.2 s at 60 ms and 15 Mbit/s, alone
    /// with its neighbour 1.2. The ones beside it stay, as the finger may go back.
    package func loadSheet(_ index: Int) {
        nearest = index
        for (passed, load) in sheetLoads where abs(passed - index) > 1 {
            load.cancel()
            sheetLoads[passed] = nil
        }
        guard let trickplay, sheets[index] == nil, sheetLoads[index] == nil else { return }
        sheetLoads[index] = Task { [weak self, client, copy] in
            let data = try? await client.trickplaySheet(
                itemID: copy.itemID, sourceID: PlayerPolicy.sourceID(copy), width: trickplay.width, index: index)
            let image = data.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
                .flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
            guard !Task.isCancelled, let self else { return }
            self.sheetLoads[index] = nil
            guard let image else { return }
            self.sheets[index] = image
            // A sheet is a whole grid of thumbnails: a long film scrubbed end to end would hold them all. Nearest to the
            // last one asked for, not to this one: it may have come in after the pointer moved on.
            for far in PlayerPolicy.sheetsToDrop(self.sheets.keys, near: self.nearest, keep: 4) { self.sheets[far] = nil }
        }
    }

    /// The chosen track's bitmaps or lines, fetched and decoded off the main actor; none when the app doesn't draw it.
    package func loadPGS() {
        let track = pgsTrack()
        // Another quality of the film: its track is 20 to 60 MB, and it is here.
        if let track, track == drawnPGS { return }
        pgsLoad?.cancel()
        pgs = []
        if subtitles.file != nil { subtitles.file = nil }
        if let track = text() { return loadText(track) }
        guard let track else { return }
        pgsLoad = Task { [weak self, client, copy] in
            let sets = try? await client.pgsSubtitles(
                itemID: copy.itemID, sourceID: PlayerPolicy.sourceID(copy), index: track.index)
            guard !Task.isCancelled, let self, self.pgsTrack()?.index == track.index else { return }
            guard let sets else { return self.pgsFailed() }
            self.pgs = sets
            if !sets.isEmpty { self.drawnPGS = track }
        }
    }

    private func loadText(_ track: MediaStream) {
        pgsLoad = Task { [weak self, client, copy] in
            let file = try? await client.textSubtitle(track, itemID: copy.itemID, sourceID: PlayerPolicy.sourceID(copy))
            let lines = await Task.detached { file.map { OfflineSubtitle.parse($0.text, format: $0.format) } }.value
            guard !Task.isCancelled, let self, self.text()?.index == track.index else { return }
            if let lines { self.subtitles.file = lines } else { self.pgsFailed() }
        }
    }

    /// This track, where the app draws it over a file Apple's player plays as it is: text beside the file, or inside it
    /// where that player doesn't list it.
    package func drawn(_ index: Int?, in streams: [MediaStream]) -> MediaStream? {
        guard PlayerPolicy.isPlainText(index, in: streams),
            let track = PlayerPolicy.track(index, type: .subtitle, in: streams)
        else { return nil }
        return track.isExternal == true || unlisted.contains(track.index) ? track : nil
    }

    /// Apple's player couldn't find this track in the file.
    package func draw(unlisted index: Int) {
        unlisted.insert(index)
        loadPGS()
    }

    package func stop() {
        loads.forEach { $0.cancel() }
        sheetLoads.values.forEach { $0.cancel() }
        pgsLoad?.cancel()
    }
}
