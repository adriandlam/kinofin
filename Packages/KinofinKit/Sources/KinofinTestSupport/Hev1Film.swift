import Foundation

/// hev1.mp4: a minute of HEVC called "hev1", as ffmpeg writes it, with its index in front, two sound tracks (English and
/// German) and two subtitles. Changed in place, so that nothing in it moves.
public struct Hev1Film: Sendable {
    public var data: Data
    /// Where it says "hev1".
    public let tag: Int

    public init() throws {
        data = try Fixture.data("hev1.mp4")
        tag =
            data.range(of: Data("hev1".utf8), in: data.range(of: Data("stsd".utf8))!.upperBound..<data.count)!
            .lowerBound
    }

    private func place(_ name: String, after: Int) -> Int? {
        data.range(of: Data(name.utf8), in: after..<data.count)?.lowerBound
    }

    /// The `name` that comes next after `after` gets another.
    public func with(_ name: String, called other: String, after: Int = 0) -> Self {
        var film = self
        let at = place(name, after: after)!
        film.data.replaceSubrange(at..<at + 4, with: Data(other.utf8))
        return film
    }

    public func with(_ bytes: [UInt8], at place: Int) -> Self {
        var film = self
        film.data.replaceSubrange(place..<place + bytes.count, with: bytes)
        return film
    }

    /// Where the decoder's settings begin, after the box's name.
    public var settings: Int { place("hvcC", after: tag)! + 4 }

    /// Without sound or subtitles: a Mac whose sound is off holds the clock of a film that has some.
    public func silent() -> Self {
        var film = self
        var at = place("trak", after: 0)! + 4
        while let next = film.place("trak", after: at) {
            film = film.with("trak", called: "free", after: at)
            at = next + 4
        }
        return film
    }

    /// The index behind the picture, as ffmpeg leaves it unless it is told otherwise. For what only looks at the index.
    public var indexLast: Data {
        let index = place("moov", after: 0)! - 4
        let media = place("mdat", after: tag)! - 4
        return data[..<index] + data[media...] + data[index..<media]
    }

    /// As Apple's player takes it.
    public var renamed: Data { with(Array("hvc1".utf8), at: tag).data }

    /// What a server gives of it.
    public func parts(_ asked: Locked<[Int64]> = Locked([])) -> @Sendable (Int64) async -> (data: Data, size: Int64)? {
        { [data] place in
            asked.value.append(place)
            guard place < data.count else { return nil }
            return (Data(data[Int(place)..<min(data.count, Int(place) + 8192)]), Int64(data.count))
        }
    }

    public static func streams(tag: String = "hev1", range: String = "SDR", beside: Bool = false) -> String {
        #"""
        [{"Type":"Video","Index":0,"Codec":"hevc","CodecTag":"\#(tag)","VideoRangeType":"\#(range)","VideoRange":"\#(range == "SDR" ? "SDR" : "HDR")","Width":128,"Height":72},
        {"Type":"Audio","Index":1,"Codec":"aac","Language":"eng","IsDefault":true,"Channels":1},
        {"Type":"Audio","Index":2,"Codec":"aac","Language":"deu","Channels":1},
        {"Type":"Subtitle","Index":3,"Codec":"mov_text","Language":"eng","IsTextSubtitleStream":true},
        {"Type":"Subtitle","Index":4,"Codec":"\#(beside ? "subrip" : "mov_text")","Language":"deu","IsExternal":\#(beside),"IsTextSubtitleStream":true}]
        """#
    }

    public static func source(_ streams: String, reasons: String = "VideoCodecTagNotSupported") -> String {
        #"""
        {"Id":"src","Container":"mov,mp4,m4a,3gp,3g2,mj2","SupportsDirectPlay":false,"SupportsTranscoding":true,"Bitrate":28000,
        "TranscodingUrl":"/videos/movie/master.m3u8?VideoCodec=h264,hevc&TranscodeReasons=\#(reasons)","MediaStreams":\#(streams)}
        """#
    }

    /// A server that has this film, and gives a player, which asks for it by the address alone, `other`.
    public func server(_ source: String, toPlayers other: Hev1Film? = nil, ranges: Bool = true) async throws
        -> SecureStubServer
    {
        let info = #"{"MediaSources":[\#(source)],"PlaySessionId":"ps"}"#
        let converted = try await ConvertedStream.files()
        return try await SecureStubServer(secure: false) { request in
            let path = request.path.split(separator: "?").first.map(String.init) ?? ""
            if path.hasSuffix("/PlaybackInfo") {
                // mpv takes every file. Apple's player names the tags it takes, and a TV only H.264, which comes as HLS.
                let said = String(decoding: request.body, as: UTF8.self)
                let isMPV = !said.contains("VideoCodecTag") && !said.contains("Hls")
                let info =
                    isMPV
                    ? info.replacing(#""SupportsDirectPlay":false"#, with: #""SupportsDirectPlay":true"#) : info
                return .status("200 OK", headers: ["Content-Type": "application/json"], body: info)
            }
            if path == "/Videos/movie/stream" {
                let film = request.path.contains("ApiKey=") ? (other ?? self).data : data
                return ranges ? .file(.init(film, type: "video/mp4")) : .status("200 OK", body: "no parts here")
            }
            if path.contains("/Subtitles/4/") {
                return .status("200 OK", body: "1\r\n00:00:01,000 --> 00:00:58,000\r\nEs hat begonnen.\r\n\r\n")
            }
            // Repackaged, as far as these tests look.
            let part = converted[String(path.dropFirst("/videos/movie/".count))]
            return part.map { .file($0) } ?? .status("404 Not Found")
        }
    }
}
