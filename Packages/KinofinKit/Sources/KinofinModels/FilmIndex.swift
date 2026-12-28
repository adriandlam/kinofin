import AVFoundation
import Foundation
import KinofinKit

/// The index of the film Play on an open page would start, read while the page stands. Apple's player shows nothing before
/// it has the whole of an MP4's index, 7 MB for two hours: a film like that ran 1.3 s after Play beside its server, 3.9 s
/// at 60 ms and 40 Mbit/s, 12.6 at 400 ms, and after 0.3 s everywhere with its index here (measured on a Mac, 2026-12-26).
/// Kept by the film's address, which names the file and the sign-in: nothing is decided here, and a film that opens some
/// other way asks for another address.
@MainActor public enum FilmIndex {
    /// One for each page that is open: each goes with its page.
    static private(set) var held: [URL: AVURLAsset] = [:]
    /// What a player has open. As an episode ends, the page below the player finds the next one, which plays by then.
    static private weak var open: AVURLAsset?

    /// For as long as its task runs, at most ten minutes: the file may be another by then. A title part way through is read
    /// at once, as its page is mostly opened to go on; any other after a second, so that looking through pages reads none.
    /// Only over Wi-Fi or a cable that costs nothing, and from nobody but the server: the address carries the sign-in.
    public static func hold(
        _ copy: PlayableCopy, of title: MergedItem, from client: JellyfinClient, prefs: Preferences = .shared,
        isFree: @escaping @Sendable () -> Bool = {
            !ProcessInfo.processInfo.isLowPowerModeEnabled && NetworkUnderneath.look()?.isFree == true
        }
    ) async {
        guard let url = address(of: copy, on: client, prefs: prefs) else { return }
        if title.resumeTicks == nil { try? await Task.sleep(for: .seconds(1)) }
        guard !Task.isCancelled, open?.url != url, await Task.detached(operation: isFree).value, await client.isThere(),
            !Task.isCancelled
        else { return }
        await hold(url)
    }

    static func hold(_ url: URL) async {
        // Weak: the player that took it has it alone from then on, and lets it go as it closes.
        weak let asset = await read(url)
        guard asset != nil else { return }
        try? await Task.sleep(for: .seconds(600))
        if held[url] === asset { held[url] = nil }
    }

    private static func read(_ url: URL) async -> AVURLAsset? {
        let asset = AVURLAsset(url: url, options: [AVURLAssetHTTPUserAgentKey: KinofinInfo.agent])
        held[url] = asset
        let isRead = await withTaskCancellationHandler {
            (try? await asset.load(.isPlayable, .duration, .tracks)) != nil
        } onCancel: {
            // It would read on without its page. Once a player has it, that is who it reads for.
            Task { @MainActor in if open !== asset { asset.cancelLoading() } }
        }
        if !isRead, held[url] === asset { held[url] = nil }
        return isRead ? asset : nil
    }

    /// Where Apple's player would find `copy`: an MP4 it plays as it is, on a line that carries it. nil for everything
    /// else, for a server only the relay reaches, and where mpv plays every film.
    static func address(of copy: PlayableCopy, on client: JellyfinClient, prefs: Preferences) -> URL? {
        guard let token = client.token, !ServerAccess.isGuarded(client.baseURL),
            CopyChoice.streamsSmoothly(copy, speed: prefs.streamRate(for: copy.serverID)) != false,
            prefs.engineSetting != .mpv,
            !TouchEngineChoice.prefersMPVForAudio(
                nightAudio: prefs.nightAudio, volumeBoost: prefs.volumeBoost, isHDR: copy.isHDR, method: .directPlay),
            // Whether it is an MP4 is asked below: a server lists every name of one.
            !TouchEngineChoice.needsMPV(
                container: "mp4", streams: copy.source.mediaStreams, audio: nil, av1: VTCapabilities.av1),
            let plays = PlaybackDecision.decide(
                copy.source, itemID: copy.itemID, baseURL: client.baseURL, token: token), plays.method == .directPlay
        else { return nil }
        return plays.url
    }

    /// The index goes with the first player that asks: a film that failed is opened anew.
    static func film(at url: URL) -> AVURLAsset {
        let film = held.removeValue(forKey: url) ?? AVURLAsset(url: url, options: [AVURLAssetHTTPUserAgentKey: KinofinInfo.agent])
        open = film
        return film
    }
}
