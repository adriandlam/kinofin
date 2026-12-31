import Foundation
import KinofinKit

/// HEVC goes by two names in an MP4, "hvc1" and "hev1", and ffmpeg writes the second unless it is told otherwise. Apple's
/// player takes only the first (`DeviceProfile.hevcTags`): a film under the other had to go through the server, which
/// repackages it, or into mpv. Where its index holds all the decoder has to know, as "hvc1" promises, the name is all that
/// differs. Such a film comes through this device's relay, which changes those four letters, and is an MP4 like any other.
/// A film that is in any way not what is expected plays as it did.
@MainActor package final class RenamedFilm {
    /// Where Apple's player finds the server for this film.
    package private(set) var route: URL
    let relay: ServerRelay

    private init(through relay: ServerRelay, at route: URL) { (self.relay, self.route) = (relay, route) }

    /// It goes with the last who has it: a page that read the index (`FilmIndex`), or a player.
    deinit { Task { [relay] in await relay.stop() } }

    /// The relay listens again, should iOS have taken its socket (`ServerRelay.route`), and where. nil when it can't.
    package func listen() async -> URL? {
        guard let now = await relay.route() else { return nil }
        route = now
        return now
    }

    // MARK: Which films

    private struct Weak { weak var film: RenamedFilm? }
    /// By their file's address: the page's and its player's are the same one, and so is the address the index was read at.
    private static var films: [URL: Weak] = [:]
    private static var looks: [URL: Task<RenamedFilm?, Never>] = [:]
    /// How long a look may take: three or four round trips to the server, as a rule.
    static var patience = Duration.seconds(5)

    /// Whether the server's words leave it possible; the film's index has the last one. Not Dolby Vision, not where the
    /// server isn't sure, not a channel, which has no index, and not a server that only a relay reaches.
    package static func mayBe(_ copy: PlayableCopy, on client: JellyfinClient) -> Bool {
        let video = copy.source.mediaStreams.filter { $0.type == .video }
        return copy.source.isMP4 && video.count == 1 && video[0].codec?.lowercased() == "hevc"
            && video[0].codecTag == "hev1" && ["SDR", "HDR10", "HLG"].contains(video[0].videoRangeType)
            && copy.source.liveStreamID == nil && client.token != nil && !ServerAccess.isGuarded(client.baseURL)
    }

    /// Whether it opens about as soon as the server's own way. Apple's player waits for the whole index, 3.6 MB for two
    /// hours: at 400 ms such a film took 16 s, and repackaged 11. At 100 ms, where the quickest answer takes 134, a
    /// resumed one was 0.4 s late. From there on its page has to have read the index.
    static func opensSoon(_ copy: PlayableCopy, on client: JellyfinClient) -> Bool {
        guard let quickest = ServerDistance.quickestAnswer(from: client.baseURL), quickest > .milliseconds(120)
        else { return true }
        let film = client.streamURL(itemID: copy.itemID, sourceID: copy.source.id).flatMap { films[$0]?.film }
        return film.map(FilmIndex.has) ?? false
    }

    /// The film a player has at this address; nil at any that is not one of these.
    static func at(_ url: URL) -> RenamedFilm? {
        guard ServerRelay.made(url) else { return nil }
        return films.values.lazy.compactMap(\.film).first { url.absoluteString.hasPrefix($0.route.absoluteString) }
    }

    /// The film, once its index has been looked at. nil for one that plays as it did, also when the index doesn't come soon.
    static func open(_ copy: PlayableCopy, on client: JellyfinClient) async -> RenamedFilm? {
        guard mayBe(copy, on: client), let file = client.streamURL(itemID: copy.itemID, sourceID: copy.source.id)
        else { return nil }
        if let film = films[file]?.film { return await film.listen() == nil ? nil : film }
        let look =
            looks[file]
            ?? Task {
                defer { looks[file] = nil }
                guard let tag = await FilmBoxes.tag(read: { await client.part(of: copy, from: $0) }) else { return nil }
                let relay = ServerRelay(to: client.baseURL, renaming: tag)
                guard let route = await relay.route() else { return nil }
                let film = RenamedFilm(through: relay, at: route)
                films = films.filter { $0.value.film != nil }
                films[file] = Weak(film: film)
                return film
            }
        looks[file] = look
        return await look.value(within: patience) ?? nil
    }
}

extension PlaybackSession {
    /// Looks into a film Apple's player may take under another name, beside the question to its server, which takes as
    /// long. nil for every other film, and for one that would open later that way.
    package func look(into copy: PlayableCopy, on client: JellyfinClient) -> Task<RenamedFilm?, Never>? {
        guard renames, RenamedFilm.mayBe(copy, on: client), RenamedFilm.opensSoon(copy, on: client) else { return nil }
        return Task { await RenamedFilm.open(copy, on: client) }
    }

    /// What a player opens of the server's answer (`PlayerPolicy.stream`): the file, renamed, where its name is all that
    /// stood between it and Apple's player.
    package func stream(
        _ info: PlaybackInfo, copy: PlayableCopy, baseURL: URL, token: String, engine: Engine, audio: Int?,
        original: Bool, look: Task<RenamedFilm?, Never>?
    ) async -> (source: MediaSource, decision: PlaybackDecision, renamed: RenamedFilm?)? {
        func stream(_ route: URL?) -> (MediaSource, PlaybackDecision)? {
            PlayerPolicy.stream(
                info, copy: copy, baseURL: baseURL, token: token, engine: engine, audio: audio, original: original,
                renamed: route)
        }
        // The server may offer another version than the one that is looked into, with its name somewhere else.
        if let look, let (offered, plain) = stream(baseURL), offered.id == copy.source.id, plain.method == .directPlay,
            let film = await look.value, let (source, decision) = stream(film.route)
        {
            return (source, decision, film)
        }
        return stream(nil).map { ($0, $1, nil) }
    }
}

/// An MP4 is boxes in boxes, each with its length and its name first. Reads a film a part at a time, and only as many parts
/// as an ordinary film takes: one for its beginning, one for its end and one for each track.
struct FilmBoxes {
    private typealias Box = (name: String, body: Range<Int64>)
    private typealias Picture = (tag: Int64, forms: [Data])

    /// Where the film calls its picture "hev1", if it is all what is expected: a whole film, not one in fragments, nothing
    /// in it locked, one track with a picture and one description of that, with the decoder's settings in it and nowhere
    /// else. nil for any other, and where the parts asked for don't come.
    /// `read`: some KB of the film from a place on, and how large all of it is.
    static func tag(read: @escaping @Sendable (Int64) async -> (data: Data, size: Int64)?) async -> Int64? {
        guard let first = await read(0) else { return nil }
        var film = FilmBoxes(read: read, size: first.size, part: first.data)
        var found: Picture?
        var media: Data?
        var at: Int64 = 0
        while at < film.size {
            guard let box = await film.box(at: at, before: film.size) else { return nil }
            switch box.name {
            case "ftyp", "free", "skip", "wide": break
            case "mdat":
                if media == nil { media = await film.bytes(box.body.lowerBound, min(8000, box.body.count)) }
            case "moov":
                guard found == nil, let picture = await film.picture(in: box.body) else { return nil }
                found = picture
            default: return nil
            }
            at = box.body.upperBound
        }
        // Settings in the picture's own data too may change midway. "hvc1" promises that they don't, and from there on
        // Apple's player showed no picture, without a word (macOS 27).
        guard let found, let media, !found.forms.contains(where: { media.range(of: $0) != nil }) else { return nil }
        return found.tag
    }

    private let read: @Sendable (Int64) async -> (data: Data, size: Int64)?
    private let size: Int64
    private var part: Data
    private var from: Int64 = 0
    private var reads = 1

    private init(read: @escaping @Sendable (Int64) async -> (data: Data, size: Int64)?, size: Int64, part: Data) {
        (self.read, self.size, self.part) = (read, size, part)
    }

    private mutating func bytes(_ at: Int64, _ count: Int) async -> Data? {
        guard at >= 0, count >= 0, at + Int64(count) <= size else { return nil }
        if at < from || at + Int64(count) > from + Int64(part.count) {
            guard reads < 12, let next = await read(at), next.size == size else { return nil }
            (part, from, reads) = (next.data, at, reads + 1)
        }
        let start = part.startIndex + Int(at - from)
        return start + count <= part.endIndex ? Data(part[start..<start + count]) : nil
    }

    private mutating func number(_ at: Int64) async -> Int64? {
        await bytes(at, 4)?.reduce(0) { $0 << 8 | Int64($1) }
    }

    private mutating func box(at: Int64, before end: Int64) async -> Box? {
        guard at + 8 <= end, var length = await number(at), let name = await bytes(at + 4, 4) else { return nil }
        var head: Int64 = 8
        if length == 1, let high = await number(at + 8), let low = await number(at + 12), high < 1 << 24 {
            (length, head) = (high << 32 | low, 16)
        }
        guard length >= head, at + length <= end else { return nil }
        return (String(decoding: name, as: UTF8.self), at + head..<at + length)
    }

    /// The first box of that name among those in `range`.
    private mutating func find(_ name: String, in range: Range<Int64>) async -> Range<Int64>? {
        var at = range.lowerBound
        while let box = await box(at: at, before: range.upperBound) {
            if box.name == name { return box.body }
            at = box.body.upperBound
        }
        return nil
    }

    private mutating func picture(in index: Range<Int64>) async -> Picture? {
        var found: Picture?
        var at = index.lowerBound
        while at < index.upperBound {
            guard let box = await box(at: at, before: index.upperBound) else { return nil }
            at = box.body.upperBound
            switch box.name {
            case "mvhd", "iods", "udta", "meta", "free", "skip": continue
            case "trak": break
            // A film in fragments (mvex), a locked one (pssh), or what nobody expects.
            default: return nil
            }
            guard let media = await find("mdia", in: box.body), let kind = await find("hdlr", in: media),
                let name = await bytes(kind.lowerBound + 8, 4)
            else { return nil }
            guard name.elementsEqual("vide".utf8) else { continue }
            guard found == nil, let picture = await description(in: media) else { return nil }
            found = picture
        }
        return found
    }

    private mutating func description(in media: Range<Int64>) async -> Picture? {
        guard let info = await find("minf", in: media), let table = await find("stbl", in: info),
            let list = await find("stsd", in: table), let count = await number(list.lowerBound + 4), count == 1,
            let entry = await box(at: list.lowerBound + 8, before: list.upperBound), entry.name == "hev1",
            // What the description of any picture begins with is 78 bytes long.
            entry.body.count > 78
        else { return nil }
        var settings: Range<Int64>?
        var at = entry.body.lowerBound + 78
        while at + 8 <= entry.body.upperBound, let box = await box(at: at, before: entry.body.upperBound) {
            switch box.name {
            case "hvcC" where settings == nil: settings = box.body
            // Its shape, colours and brightness.
            case "btrt", "clap", "clli", "colr", "fiel", "gama", "mdcv", "pasp": break
            // Dolby Vision (dvcC and others), a locked film (sinf), a picture for each eye (vexu), or what nobody expects.
            default: return nil
            }
            at = box.body.upperBound
        }
        guard let settings, settings.count <= 8192, let config = await bytes(settings.lowerBound, settings.count),
            let forms = Self.forms(in: config)
        else { return nil }
        return (list.lowerBound + 12, forms)
    }

    /// Which sizes and forms the picture has (its SPS), when all three sets a decoder starts with (VPS, SPS and PPS) are
    /// there and none is empty. "hev1" may leave them to the picture's own data, where Apple's player doesn't look:
    /// renamed, such a film is black.
    static func forms(in config: Data) -> [Data]? {
        let bytes = [UInt8](config)
        guard bytes.count > 22 else { return nil }
        var at = 23
        var sets: [UInt8: [Data]] = [:]
        for _ in 0..<bytes[22] {
            guard at + 3 <= bytes.count else { return nil }
            let kind = bytes[at] & 0x3F
            let count = Int(bytes[at + 1]) << 8 | Int(bytes[at + 2])
            at += 3
            for _ in 0..<count {
                guard at + 2 <= bytes.count else { return nil }
                let length = Int(bytes[at]) << 8 | Int(bytes[at + 1])
                at += 2
                // Two bytes are only its own name.
                guard length > 2, at + length <= bytes.count else { return nil }
                sets[kind, default: []].append(Data(bytes[at..<at + length]))
                at += length
            }
        }
        return sets[32] == nil || sets[34] == nil ? nil : sets[33]
    }
}
