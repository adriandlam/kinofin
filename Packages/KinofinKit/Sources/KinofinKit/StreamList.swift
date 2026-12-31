import Foundation

/// The list of a converted stream's segments. Jellyfin makes one every three seconds and writes its whole address, all
/// 600 bytes of it, for each: 1.6 MB for two hours of film, not compressed, and nothing plays before the last line is
/// there. At 5 Mbit/s that was three of the seven seconds a film took to start. AVPlayer fetches the list twice.
enum StreamList {
    /// The whole list, out of its first lines, its size and how long the film runs; nil when the three don't agree.
    static func whole(_ head: Data, size: Int64, lasting ticks: Int64) -> Data? {
        let text = String(decoding: head, as: UTF8.self)
        // By scalars, as a server on Windows ends a line with "\r\n", which is one character.
        let first = /#EXTINF:([\d.]+)(,[^\r\n]*(\r?\n)[^\r\n]*\/)0(\.\w+\?[^\r\n]*&runtimeTicks=)0(&actualSegmentLengthTicks=)(\d+)\r?\n/
            .matchingSemantics(.unicodeScalar)
        guard let segment = text.firstMatch(of: first), let long = Int64(segment.6), long > 0, ticks > 0 else { return nil }
        let newline = segment.3
        var list = String(text[..<segment.range.lowerBound])
        // Only a picture the server converts is sure to be cut into equal parts; a copied one is cut at its own whole
        // frames, never before the time is up. So when none is longer than the first, all are as long, but for the last.
        guard list.contains("#EXT-X-TARGETDURATION:\(long / 10_000_000)\(newline)") else { return nil }
        for (number, start) in stride(from: 0, to: ticks, by: Int(long)).enumerated() {
            let left = min(long, ticks - start)
            list += "#EXTINF:" + (left == long ? String(segment.1) : String(format: "%.6f", Double(left) / 1e7))
            list += "\(segment.2)\(number)\(segment.4)\(start)\(segment.5)\(left)\(newline)"
        }
        let made = Data((list + "#EXT-X-ENDLIST\(newline)").utf8)
        return made.count == size && made.starts(with: head) ? made : nil
    }

    /// The address of the segment that plays at `seconds`, as the list has it; nil when the list, or what has come of it,
    /// ends before.
    static func segment(at seconds: Double, in list: Data) -> String? { segments(from: seconds, in: list, 1).first }

    /// So many, from that one on.
    private static func segments(from seconds: Double, in list: Data, _ count: Int) -> [String] {
        // By bytes, here and below: as text a long film's list took 80 ms.
        list.withUnsafeBytes { bytes in
            let lines = bytes.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
            var end = 0.0
            var found: [String] = []
            // Without the last line: of a list that is still coming it may be half of one.
            for (length, address) in zip(lines, lines.dropFirst().dropLast())
            where length.starts(with: "#EXTINF:".utf8) {
                end += Double(text(length.dropFirst(8).prefix { $0 != UInt8(ascii: ",") })) ?? 0
                if end > seconds { found.append(text(address.prefix { $0 != UInt8(ascii: "\r") })) }
                if found.count == count { break }
            }
            return found
        }
    }

    private static func text(_ bytes: some Collection<UInt8>) -> String { String(decoding: bytes, as: UTF8.self) }

    /// What a player opens a stream with, on this device: what comes before every segment (`start`), the segment at the
    /// place it starts from (`there`), the one after that, the place's as if it were the film's first (`first`), and one
    /// with nothing in it.
    struct Files {
        let start, first, there, next, empty: URL
        init(in folder: URL) {
            start = folder.appending(path: "start.mp4")
            first = folder.appending(path: "first.mp4")
            there = folder.appending(path: "there.mp4")
            next = folder.appending(path: "next.mp4")
            empty = folder.appending(path: "empty.mp4")
        }
    }

    /// The list with these files in it, and the addresses at the server that they are for. The last segment has none after
    /// it, and is its own `next`.
    ///
    /// Three more entries, a thousandth of a second each, are for how FFmpeg reads a list:
    /// - mpv opens a stream at its first segment and then goes to the place. So `first` is in front, twice: with a segment at
    ///   the server after it, FFmpeg would ask for that one meanwhile.
    /// - Before it gives out a segment it waits until the server answers for the one after it. So `empty` is behind `next`.
    ///   Without it the film stopped where `there` ends.
    static func placed(
        _ list: Data, at seconds: Double, with files: Files
    ) -> (list: Data, start: URL, there: URL, next: URL)? {
        let length = Data("#EXTINF:".utf8)
        let names = segments(from: seconds, in: list, 2)
        guard let there = names.first.flatMap({ URL(string: $0) }), let next = names.last.flatMap({ URL(string: $0) }),
            let place = list.range(of: Data(names[0].utf8)),
            let after = list.range(of: Data(names[names.count - 1].utf8)),
            let map = list.range(of: Data("#EXT-X-MAP:URI=\"".utf8)),
            let quote = list[map.upperBound...].firstIndex(of: UInt8(ascii: "\"")),
            let start = URL(string: text(list[map.upperBound..<quote])), let first = list.range(of: length),
            let comma = list[first.upperBound...].firstIndex(of: UInt8(ascii: ",")),
            let long = Double(text(list[first.upperBound..<comma])), long > 0.003
        else { return nil }
        func entry(_ file: URL) -> String { "#EXTINF:0.001,\n\(file.absoluteString)\n" }
        // At the beginning the first segment is the place's own.
        let isFirst = list[first.upperBound..<place.lowerBound].range(of: length) == nil
        // From its end, as each change moves what comes after it.
        var placed = list
        placed.insert(contentsOf: entry(files.empty).utf8, at: after.upperBound + 1)
        if after != place { placed.replaceSubrange(after, with: files.next.absoluteString.utf8) }
        placed.replaceSubrange(place, with: files.there.absoluteString.utf8)
        placed.replaceSubrange(
            first.upperBound..<comma, with: String(format: "%.6f", long - (isFirst ? 0.001 : 0.003)).utf8)
        if !isFirst {
            placed.insert(contentsOf: (entry(files.first) + entry(files.first)).utf8, at: first.lowerBound)
        }
        placed.replaceSubrange(map.upperBound..<quote, with: files.start.absoluteString.utf8)
        return (placed, start, there, next)
    }

    /// A segment with its times counted from 0, as the first one's are.
    static func fromZero(_ segment: Data) -> Data {
        var bytes = [UInt8](segment)
        var zero: [UInt64: UInt64] = [:]
        func number(_ at: Int, _ length: Int) -> UInt64 { bytes[at..<at + length].reduce(0) { $0 << 8 | UInt64($1) } }
        func boxes(_ range: Range<Int>, _ body: (_ kind: String, _ at: Int, _ end: Int) -> Void) {
            var at = range.lowerBound
            while at + 16 <= range.upperBound {
                let end = at + Int(number(at, 4))
                guard end >= at + 8, end <= range.upperBound else { return }
                body(String(decoding: bytes[at + 4..<at + 8], as: UTF8.self), at, end)
                at = end
            }
        }
        boxes(0..<bytes.count) { kind, at, end in
            // An index with times of its own.
            if kind == "sidx" { bytes.replaceSubrange(at + 4..<at + 8, with: "free".utf8) }
            guard kind == "moof" else { return }
            boxes(at + 8..<end) { kind, at, end in
                guard kind == "traf" else { return }
                var track: UInt64 = 0
                boxes(at + 8..<end) { kind, at, end in
                    if kind == "tfhd" { track = number(at + 12, 4) }
                    let length = bytes[at + 8] == 1 ? 8 : 4
                    guard kind == "tfdt", end >= at + 12 + length else { return }
                    let time = number(at + 12, length)
                    let new = time &- zero[track, default: time]
                    zero[track] = time &- new
                    for i in 0..<length {
                        bytes[at + 12 + i] = UInt8(truncatingIfNeeded: new >> UInt64(8 * (length - 1 - i)))
                    }
                }
            }
        }
        return Data(bytes)
    }

    /// The list with whole addresses, for a player that has it from the app and doesn't know where it is kept.
    static func absolute(_ list: Data, at address: URL) -> Data {
        let folder = address.deletingLastPathComponent().absoluteString.prefix { $0 != "?" }
        var whole = Data()
        list.withUnsafeBytes { bytes in
            // A server on Windows ends a line with both.
            for line in bytes.split(whereSeparator: { $0 == UInt8(ascii: "\n") || $0 == UInt8(ascii: "\r") }) {
                if line.starts(with: "#EXT-X-MAP".utf8) {
                    whole.append(contentsOf: text(line).replacing("URI=\"", with: "URI=\"\(folder)").utf8)
                } else {
                    if line.first != UInt8(ascii: "#") { whole.append(contentsOf: folder.utf8) }
                    whole.append(contentsOf: line)
                }
                whole.append(UInt8(ascii: "\n"))
            }
        }
        return whole
    }
}

extension JellyfinClient {
    /// The segments of a film the server converts, with whole addresses. `stream`: the playlist AVPlayer and mpv open
    /// (`PlaybackDecision`), which names the list of them.
    package func segments(of stream: URL, lasting ticks: Int64) async throws -> Data {
        let address = try await list(of: stream)
        let (list, response) = try await transport.send(URLRequest(url: address)) {
            StreamList.whole($0, size: $1, lasting: ticks)
        }
        guard (200..<300).contains(response.statusCode) else { throw JellyfinError.server(status: response.statusCode) }
        // One that still grows is the player's to ask for again.
        guard list.range(of: Data("#EXT-X-ENDLIST".utf8), options: .backwards) != nil else { throw JellyfinError.decoding }
        return StreamList.absolute(list, at: address)
    }

    /// `segments` for a player that starts at `seconds`, with what it needs for that in `folder`: it opens the film
    /// there and asks the server only for what follows. mpv asked for the film's beginning first, whatever its place,
    /// so Jellyfin converted from 0:00, stopped, and began again. When that can't be had it is the list alone, but not
    /// from a server that says it can't make them (`begin`).
    package func segments(
        of stream: URL, lasting ticks: Int64, from seconds: Double, in folder: URL
    ) async throws -> Data {
        let list = try await segments(of: stream, lasting: ticks)
        let files = StreamList.Files(in: folder)
        guard let placed = StreamList.placed(list, at: seconds, with: files) else { return list }
        async let there = segment(placed.there)
        // Jellyfin starts at 0:00 for what comes before every segment, unless it has started already: this one goes ahead.
        try? await Task.sleep(for: .milliseconds(50))
        async let start = segment(placed.start)
        // With the place just before a segment's end the film would stop at once.
        async let next = segment(placed.next)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let segment = try await there
            try await start.write(to: files.start)
            try segment.write(to: files.there)
            try StreamList.fromZero(segment).write(to: files.first)
            try await next.write(to: files.next)
            try Data().write(to: files.empty)
            return placed.list
        } catch JellyfinError.server(status: 500) {
            throw JellyfinError.server(status: 500)
        } catch {
            return list
        }
    }

    /// The server has it once it has converted that far, which on disks that were asleep takes longer than an answer may.
    private func segment(_ address: URL) async throws -> Data {
        var request = URLRequest(url: address)
        request.timeoutInterval = 60
        request.setValue(KinofinInfo.agent, forHTTPHeaderField: "User-Agent")
        return try await whileReachable { [request] in
            let (data, response) = try await transport.send(request)
            guard (200..<300).contains(response.statusCode) else {
                throw JellyfinError.server(status: response.statusCode)
            }
            return data
        }
    }

    /// Has the server make `stream` from `seconds` on, for a player about to go there. AVPlayer asks for what comes
    /// before every segment first, and Jellyfin starts at 0:00 for that; asked for the place then, it stops and starts
    /// again, and the film waited for both. Too late this changes nothing.
    ///
    /// False when the server says that it can't: its converter breaks over the first segment, as with a graphics driver
    /// that doesn't work, or has no folder to write to. Jellyfin 12.4 tells only whoever asks first, and leaves
    /// everybody after that without an answer. A proxy's 502 or 504 says nothing of the kind: the server may still be
    /// at it.
    @discardableResult package func begin(_ stream: URL, at seconds: Double, lasting ticks: Int64) async -> Bool {
        do {
            let address = try await list(of: stream)
            let (list, answer) = try await transport.send(
                URLRequest(url: address),
                whole: { head, size in
                    let list = StreamList.whole(head, size: size, lasting: ticks) ?? head
                    return StreamList.segment(at: seconds, in: list).map { _ in list }
                })
            guard answer.statusCode != 500 else { return false }
            guard let name = StreamList.segment(at: seconds, in: list),
                let segment = URL(string: name, relativeTo: address)
            else { return true }
            var request = URLRequest(url: segment)
            // One byte: it comes when the segment is there, and the player fetches that itself.
            request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
            request.setValue(KinofinInfo.agent, forHTTPHeaderField: "User-Agent")
            return try await transport.send(request).1.statusCode != 500
        } catch JellyfinError.server(status: 500) {
            return false
        } catch {
            return true
        }
    }

    /// The address of the list of its segments, which its first playlist names.
    private func list(of stream: URL) async throws -> URL {
        let names = try await playlist(at: stream).split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("#") }
        guard let name = names.first, let address = URL(string: String(name), relativeTo: stream) else {
            throw JellyfinError.decoding
        }
        return address.absoluteURL
    }
}
