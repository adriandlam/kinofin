import Foundation
import KinofinKit

package struct PlayerChanges: Codable, Equatable {
    package var speed: Float = 1
    package var audioOffset: Double = 0
    package var subtitleOffset: Double = 0
    package var fills = false
    /// Play Anyway for a downloaded HDR title only mpv opens. Optional, so what was saved before it still loads.
    package var playsHDRInMPV: Bool?
}

/// One entry per server and series (or movie), ordered by the last change.
@MainActor package struct PlayerMemory {
    static let capacity = 200
    let preferences: Preferences

    package init(preferences: Preferences) { self.preferences = preferences }

    private struct Entry: Codable {
        let key: String
        var changes: PlayerChanges
    }

    package func changes(for key: String) -> PlayerChanges {
        return entries().last { $0.key == key }?.changes ?? PlayerChanges()
    }

    package func remember<Value>(_ value: Value, at field: WritableKeyPath<PlayerChanges, Value>, for key: String) {
        var saved = entries()
        var changes = saved.last { $0.key == key }?.changes ?? PlayerChanges()
        changes[keyPath: field] = value
        saved.removeAll { $0.key == key }
        if changes != PlayerChanges() { saved.append(Entry(key: key, changes: changes)) }
        save(saved)
    }

    private func entries() -> [Entry] {
        if let data = preferences.playerMemoryData {
            return (try? JSONDecoder().decode([Entry].self, from: data)).map { Array($0.suffix(Self.capacity)) } ?? []
        }
        // Legacy dictionaries had no order. Import once so an evicted entry cannot return from them.
        let saved = preferences.legacyPlayerMemoryKeys.suffix(Self.capacity).map { key in
            Entry(key: key, changes: PlayerChanges(speed: Float(preferences.speed(for: key)),
                audioOffset: preferences.audioOffset(for: key), subtitleOffset: preferences.subtitleOffset(for: key)))
        }
        if !saved.isEmpty { save(saved) }
        return saved
    }

    private func save(_ entries: [Entry]) {
        preferences.playerMemoryData = try? JSONEncoder().encode(Array(entries.suffix(Self.capacity)))
    }
}
