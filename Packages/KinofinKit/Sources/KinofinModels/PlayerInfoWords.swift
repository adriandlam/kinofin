import Foundation
import KinofinKit

public enum PlayerInfoWords {
    public static func engine(_ kind: Engine) -> String {
        switch kind {
        case .avPlayer: "AVPlayer"
        case .mpv: "mpv"
        }
    }

    public static func why(method: PlayMethod?, reasons: [String], idiom: DeviceIdiom = .phone) -> String {
        let device = FirstRunPresentation.devicePhrase(idiom)
        if method == .directPlay { return "\(idiom.thisDevice) plays the file as it is." }
        let words = PlaybackDecision.reasonText(reasons)
        if let first = words.first {
            return ([first] + words.dropFirst().map { $0.prefix(1).lowercased() + $0.dropFirst() })
                .formatted(.list(type: .and))
        }
        return method == .directStream ? "The server repackages the file for \(device)." : method == .transcode ? "The server converts the file for \(device)." : "Waiting for the server’s playback decision."
    }

    public static func playback(_ method: PlayMethod) -> String {
        switch method {
        case .directPlay: "Direct Play"
        case .directStream: "Direct Stream"
        case .transcode: "Transcoding"
        }
    }

    public static func track(_ stream: MediaStream) -> String {
        let format = MediaWording.codec(stream.codec)
        let channels = stream.type == .audio ? MediaWording.channels(stream) : nil
        let detail = [format, channels].compactMap { $0 }.joined(separator: " ")
        return [TrackLabels.language(stream.language), detail.isEmpty ? nil : detail].compactMap { $0 }.joined(separator: ", ")
    }
}
