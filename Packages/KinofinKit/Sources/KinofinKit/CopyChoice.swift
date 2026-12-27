#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif
import Foundation

/// One way to play a title: a media source on one server.
public struct PlayableCopy: Hashable, Sendable, Identifiable {
    public let serverID: String
    public let serverName: String
    public let itemID: String
    public let source: MediaSource

    public init(serverID: String, serverName: String, itemID: String, source: MediaSource) {
        self.serverID = serverID
        self.serverName = serverName
        self.itemID = itemID
        self.source = source
    }

    public var id: String { "\(serverID)/\(itemID)/\(source.id ?? "")" }
    public var quality: String { CopyChoice.quality(source) }

    var video: MediaStream? { source.mediaStreams.first { $0.type == .video } }
    public var isHDR: Bool { video.map(CopyChoice.isHDR) ?? false }
    public var videoRangeType: String? { video?.videoRangeType }
    public var isAV1: Bool { video?.codec?.lowercased() == "av1" }
    var height: Int { video?.height ?? 0 }
    public var width: Int { video?.width ?? 0 }
}

/// What this device's main display can show.
public struct DisplayCapabilities: Hashable, Sendable {
    public var supportsHDR: Bool
    /// In pixels.
    public var maxHeight: Int

    public init(supportsHDR: Bool, maxHeight: Int) {
        self.supportsHDR = supportsHDR
        self.maxHeight = maxHeight
    }

    @available(iOSApplicationExtension, unavailable)
    @MainActor public static func current() -> DisplayCapabilities {
        #if os(macOS)
        guard let screen = NSScreen.main else { return DisplayCapabilities(supportsHDR: false, maxHeight: 1080) }
        return DisplayCapabilities(
            supportsHDR: screen.maximumPotentialExtendedDynamicRangeColorComponentValue > 1,
            maxHeight: Int(screen.frame.height * screen.backingScaleFactor))
        #elseif os(iOS)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.filter { $0.session.role == .windowApplication }
        // The screen the app is on (the foreground window's, with Stage Manager across two displays).
        let local = (windows.first { $0.activationState == .foregroundActive } ?? windows.first)?.screen
        // Another screen judges only when it mirrors this one (AirPlay or a cable): an extended display shows its own windows.
        guard let screen = UIScreen.screens.first(where: { $0 !== local && $0.mirrored === local }) ?? local
        else { return DisplayCapabilities(supportsHDR: false, maxHeight: 1080) }
        // Video plays in landscape; nativeBounds is always portrait, so its short side is the height.
        return DisplayCapabilities(
            supportsHDR: screen.potentialEDRHeadroom > 1,
            maxHeight: Int(min(screen.nativeBounds.width, screen.nativeBounds.height)))
        #endif
    }
}

public enum CopyChoice {
    public enum Mode {
        case bestPicture
        case automatic(speeds: [String: Int], local: Set<String> = [])
    }

    private static let unknownBitrate = 20_000_000

    /// Nil means this server hasn't been measured on the current network.
    public static func streamsSmoothly(_ copy: PlayableCopy, speed: Int?) -> Bool? {
        guard let speed, speed > 0 else { return nil }
        guard let bitrate = copy.source.bitrate, bitrate > 0 else { return speed >= unknownBitrate }
        return Double(bitrate) <= Double(speed) * 0.8
    }

    /// "4K HDR", "4K", "1080p", "720p", "SD": by width, as letterboxed films are short for their class.
    public static func quality(_ source: MediaSource) -> String {
        guard let video = source.mediaStreams.first(where: { $0.type == .video }) else { return "SD" }
        let width = video.width ?? 0
        let base =
            switch width {
            case 3200...: "4K"
            case 1700...: "1080p"
            case 1100...: "720p"
            default: "SD"
            }
        return isHDR(video) && base != "SD" ? "\(base) HDR" : base
    }

    static func isHDR(_ video: MediaStream) -> Bool {
        if let type = video.videoRangeType, !type.isEmpty, type.uppercased() != "SDR", type.uppercased() != "UNKNOWN" {
            return true
        }
        return video.videoRange?.uppercased() == "HDR"
    }

    /// The copy Play plays: on an HDR display the best picture; on SDR, an SDR copy that fits the display before a
    /// bigger one, so nothing is tone-mapped or scaled down that needn't be. Copies on servers that aren't answering
    /// are passed over.
    /// `prefer` is Settings' Play: a server whose copy plays first when it has one and answers.
    /// `fits` is the phone's link: whether a copy streams as it is over it. It only chooses between copies of equal
    /// picture, so an HDR phone on cellular keeps the 4K HDR copy.
    public static func defaultCopy(
        _ copies: [PlayableCopy], display: DisplayCapabilities, unreachable: Set<String>, prefer: String? = nil,
        mode: Mode = .bestPicture, fits: ((PlayableCopy) -> Bool)? = nil
    ) -> PlayableCopy? {
        let reachable = copies.filter { !unreachable.contains($0.serverID) }
        let preferred = reachable.filter { $0.serverID == prefer }
        let candidates = preferred.isEmpty ? reachable : preferred
        func score(_ c: PlayableCopy) -> [Int] {
            let fit = fits.map { $0(c) ? 1 : 0 } ?? 0
            return display.supportsHDR
                ? [c.isHDR ? 1 : 0, c.width, fit]
                : [c.isHDR ? 0 : 1, c.height <= display.maxHeight ? 1 : 0, c.height <= display.maxHeight ? c.width : -c.width, fit]
        }
        func bestPicture(_ copies: [PlayableCopy]) -> PlayableCopy? {
            copies.max { score($0).lexicographicallyPrecedes(score($1)) }
        }
        if case .automatic(let speeds, let local) = mode, preferred.isEmpty {
            let measured = candidates.filter { speeds[$0.serverID, default: 0] > 0 }
            if !measured.isEmpty {
                let smooth = candidates.filter { local.contains($0.id) || streamsSmoothly($0, speed: speeds[$0.serverID]) == true }
                if let best = bestPicture(smooth) { return best }
                func headroom(_ copy: PlayableCopy) -> Double {
                    let bitrate = copy.source.bitrate.flatMap { $0 > 0 ? $0 : nil } ?? unknownBitrate
                    return Double(speeds[copy.serverID, default: 0]) / Double(bitrate)
                }
                return measured.max {
                    let a = headroom($0), b = headroom($1)
                    return a == b ? score($0).lexicographicallyPrecedes(score($1)) : a < b
                }
            }
        }
        return bestPicture(candidates)
    }
}
