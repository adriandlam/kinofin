import Foundation

/// What plays a title.
public enum Engine: String, Codable, Sendable { case avPlayer, mpv }

/// Settings › Playback › Player.
public enum EngineSetting: String, CaseIterable, Sendable { case automatic, avPlayer, mpv }
