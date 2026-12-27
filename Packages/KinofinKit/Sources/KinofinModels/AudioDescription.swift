import Foundation
import KinofinKit

public enum AudioDescription {
    public static func matches(_ stream: MediaStream) -> Bool {
        let title = /\b(?:Audio\s+Description|Described|Descriptive|AD)\b/.ignoresCase()
        return [stream.title, stream.displayTitle].compactMap { $0 }.contains { $0.contains(title) }
    }

    public static func preferredIndex(_ streams: [MediaStream], language: String?, enabled: Bool) -> Int? {
        let audio = streams.filter { $0.type == .audio }
        guard let baseline = PlaybackDecision.preferredAudioIndex(audio, language: language),
            let selected = audio.first(where: { $0.index == baseline }) else { return nil }
        let matching = audio.filter { $0.language == selected.language && matches($0) == enabled }
        return PlaybackDecision.preferredAudioIndex(matching, language: selected.language) ?? baseline
    }
}
