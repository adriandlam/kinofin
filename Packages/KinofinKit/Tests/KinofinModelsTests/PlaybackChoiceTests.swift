import KinofinKit
import KinofinModels
import Testing

private func copy(_ server: String, height: Int, hdr: Bool) -> PlayableCopy {
    let video = MediaStream(
        type: "Video", index: 0, videoRange: hdr ? "HDR" : "SDR", videoRangeType: hdr ? "HDR10" : "SDR", width: height * 16 / 9,
        height: height)
    return PlayableCopy(serverID: server, serverName: server, itemID: "i-\(server)", source: MediaSource(id: "m-\(server)", container: "mkv", mediaStreams: [video]))
}

private let uhd = copy("edinburgh", height: 2160, hdr: true)
private let hd = copy("home", height: 1080, hdr: false)

@Test func unreachableFallsBack() {
    let plan = PlaybackChoice.plan(chosen: uhd, copies: [uhd, hd], unreachable: ["edinburgh"], device: .mac, reencodesVideo: { _ in false })
    #expect(plan == .fallBack(to: hd, reason: "edinburgh isn’t reachable."))
}

/// The only copy, on a server that is down: nothing plays, and the reason is the server.
@Test func noOtherCopyPlaysNothing() {
    let plan = PlaybackChoice.plan(chosen: uhd, copies: [uhd], unreachable: ["edinburgh"], device: .mac, reencodesVideo: { _ in false })
    #expect(plan == .none(reason: "edinburgh isn’t reachable."))
}

@Test func hdrReencodeUsesOtherCopy() {
    let plan = PlaybackChoice.plan(chosen: uhd, copies: [uhd, hd], unreachable: [], device: .mac, reencodesVideo: { $0 == uhd })
    #expect(plan == .fallBack(to: hd, reason: "The 4K HDR copy would lose HDR."))
}

@Test func hdrReencodeAsksWhenAlone() {
    let plan = PlaybackChoice.plan(chosen: uhd, copies: [uhd], unreachable: [], device: .mac, reencodesVideo: { _ in true })
    #expect(plan == .ask(question: "Turning on these subtitles means edinburgh re-encodes the video in SDR. Play in SDR?", copy: uhd))
}

/// Converting an SDR copy loses nothing worth asking about; a copy served as it is just plays.
@Test func plainCasesPlay() {
    #expect(PlaybackChoice.plan(chosen: hd, copies: [uhd, hd], unreachable: [], device: .mac, reencodesVideo: { _ in true }) == .play(hd))
    #expect(PlaybackChoice.plan(chosen: uhd, copies: [uhd, hd], unreachable: [], device: .mac, reencodesVideo: { _ in false }) == .play(uhd))
}

@Test func remuxOrConvertFromReasons() {
    #expect(!PlaybackDecision.convertsVideo(["ContainerNotSupported", "AudioCodecNotSupported"]))
    #expect(PlaybackDecision.convertsVideo(["SubtitleCodecNotSupported"]))
    #expect(PlaybackDecision.convertsVideo(["VideoCodecNotSupported"]))
    // The server rewrites the tag and drops the Dolby Vision a player doesn't list, and copies the picture.
    #expect(!PlaybackDecision.convertsVideo(["VideoRangeTypeNotSupported", "VideoCodecTagNotSupported"]))
    #expect(PlaybackDecision.reasonText(["ContainerNotSupported", "AudioCodecNotSupported"]) == ["The file’s container", "The audio format"])
    #expect(PlaybackDecision.reasonText(["ContainerNotSupported", "VideoCodecTagNotSupported"]) == ["The file’s container"])
    #expect(PlaybackDecision.reasonText(["SubtitleCodecNotSupported", "SomethingNew"]) == ["Subtitles burned in", "Something new"])
}

/// Why the video would be re-encoded is said as it is: the subtitles, the connection, or the file's format. Every
/// question blamed the subtitles, with none on.
@Test func theQuestionSaysWhy() {
    func question(_ why: PlaybackChoice.Reencode, device: DeviceIdiom = .mac) -> String? {
        if case .ask(let text, _) = PlaybackChoice.plan(chosen: uhd, copies: [uhd], unreachable: [], device: device, reencodesVideo: { _ in true }, why: why) {
            return text
        }
        return nil
    }
    #expect(question(.subtitles) == "Turning on these subtitles means edinburgh re-encodes the video in SDR. Play in SDR?")
    #expect(question(.format) == "edinburgh has to re-encode this video in SDR for this Mac. Play in SDR?")
    #expect(question(.format, device: .pad) == "edinburgh has to re-encode this video in SDR for this iPad. Play in SDR?")
}
