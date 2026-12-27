import AVFoundation

/// Twelve seconds of noise in parts of two, as a server that converts a title hands it out: playlists and parts, by the
/// path under the one of the first playlist, "master.m3u8". Both players take it.
public final class ConvertedStream: NSObject, AVAssetWriterDelegate {
    public static let seconds = 12
    private var parts: [Data] = []

    public func assetWriter(
        _ writer: AVAssetWriter, didOutputSegmentData segmentData: Data, segmentType: AVAssetSegmentType,
        segmentReport: AVAssetSegmentReport?
    ) { parts.append(segmentData) }

    public static func files() async throws -> [String: SecureStubServer.File] {
        let parts = try await made()
        let names = parts.indices.map { "hls1/main/\($0 - 1).mp4" }
        // The addresses are relative, as in Jellyfin's own.
        let master = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=100000,CODECS=\"mp4a.40.2\"\nmain.m3u8?MediaSourceId=src\n"
        let main =
            "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:3\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-MAP:URI=\"\(names[0])\"\n"
            + names.dropFirst().map { "#EXTINF:2.0,\n\($0)\n" }.joined() + "#EXT-X-ENDLIST\n"
        let list = "application/vnd.apple.mpegurl"
        var files = [
            "master.m3u8": SecureStubServer.File(Data(master.utf8), type: list),
            "main.m3u8": .init(Data(main.utf8), type: list),
        ]
        for (name, part) in zip(names, parts) { files[name] = .init(part, type: "audio/mp4") }
        return files
    }

    /// First what every part needs, then the parts.
    private static func made() async throws -> [Data] {
        let rate = 44_100
        let frames = 4_410
        let stream = ConvertedStream()
        let writer = AVAssetWriter(contentType: .mpeg4Movie)
        writer.outputFileTypeProfile = .mpeg4AppleHLS
        writer.preferredOutputSegmentInterval = CMTime(value: 2, timescale: 1)
        writer.initialSegmentStartTime = .zero
        writer.delegate = stream
        let input = AVAssetWriterInput(
            mediaType: .audio,
            outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 64_000,
            ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2)!
        // Silence came to 1 KB a part: a player reads more than that only to see what it is.
        let noise = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        noise.frameLength = noise.frameCapacity
        for channel in 0..<2 {
            for frame in 0..<frames { noise.floatChannelData![channel][frame] = .random(in: -0.1...0.1) }
        }
        for piece in 0..<(seconds * rate / frames) {
            while !input.isReadyForMoreMediaData, writer.status == .writing {
                try await Task.sleep(for: .milliseconds(2))
            }
            var timing = CMSampleTimingInfo(
                duration: CMTime(value: 1, timescale: Int32(rate)),
                presentationTimeStamp: CMTime(value: Int64(piece * frames), timescale: Int32(rate)),
                decodeTimeStamp: .invalid)
            var sample: CMSampleBuffer?
            CMSampleBufferCreate(
                allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
                formatDescription: format.formatDescription, sampleCount: frames, sampleTimingEntryCount: 1,
                sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample)
            try sample!.setDataBuffer(fromAudioBufferList: noise.audioBufferList)
            guard input.append(sample!) else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        }
        input.markAsFinished()
        await writer.finishWriting()
        return stream.parts
    }
}
