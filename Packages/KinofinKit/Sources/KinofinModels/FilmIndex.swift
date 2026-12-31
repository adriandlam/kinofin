import AVFoundation
import Foundation
import KinofinKit

/// The index of the film Play on an open page would start, read while the page stands. Apple's player shows nothing before
/// it has the whole of an MP4's index, 7 MB for two hours: a film like that ran 1.3 s after Play beside its server, 3.9 s
/// at 60 ms and 40 Mbit/s, 12.6 at 400 ms, and after 0.3 s everywhere with its index here (measured on a Mac, 2026-12-26).
/// Kept by the film's address, which names the file and the sign-in: nothing is decided here, and a film that opens some
/// other way asks for another address.
@MainActor public enum FilmIndex {
    /// The two read last, the latest at the end: the open page's and, below it, that of Home's first card, which was read
    /// anew each time somebody came back to Home. No more than two: a two-hour film's takes 35 MB of memory.
    static private(set) var held: [AVURLAsset] = [] {
        didSet { films = films.filter { film in held.contains { $0.url == film.key } } }
    }
    /// What keeps the way to a renamed film open while its index is held.
    static private var films: [URL: RenamedFilm] = [:]
    /// What a player has open. As an episode ends, the page below the player finds the next one, which plays by then.
    static private weak var open: AVURLAsset?

    /// For ten minutes at most: the file may be another by then. A title part way through is read at once, as its page is
    /// mostly opened to go on; any other after a second, so that looking through pages reads none. One not read to its end
    /// goes with the page that asked for it.
    /// Only over Wi-Fi or a cable that costs nothing, and from nobody but the server: the address carries the sign-in.
    public static func hold(
        _ copy: PlayableCopy, of title: MergedItem, from client: JellyfinClient, prefs: Preferences = .shared,
        isFree: @escaping @Sendable () -> Bool = {
            !ProcessInfo.processInfo.isLowPowerModeEnabled && NetworkUnderneath.look()?.isFree == true
        }
    ) async {
        #if os(iOS)
        // An SDR one is mpv's here (`TouchPlayerModel.open`).
        let mayBeRenamed = copy.isHDR && RenamedFilm.mayBe(copy, on: client)
        #else
        let mayBeRenamed = RenamedFilm.mayBe(copy, on: client)
        #endif
        guard var url = address(of: copy, on: client, prefs: prefs, renamed: mayBeRenamed ? client.baseURL : nil)
        else { return }
        if title.resumeTicks == nil { try? await Task.sleep(for: .seconds(1)) }
        guard !Task.isCancelled, open?.url != url, await Task.detached(operation: isFree).value, await client.isThere(),
            !Task.isCancelled
        else { return }
        var film: RenamedFilm?
        if mayBeRenamed {
            film = await RenamedFilm.open(copy, on: client)
            guard let film, !Task.isCancelled,
                let its = address(of: copy, on: client, prefs: prefs, renamed: film.route), open?.url != its
            else { return }
            url = its
        }
        await hold(url, of: film)
    }

    static func hold(_ url: URL, of film: RenamedFilm? = nil) async {
        // Its page is back: as it was read.
        if let at = held.firstIndex(where: { $0.url == url && $0.isRead }) { return held.append(held.remove(at: at)) }
        // Weak: the player that took it has it alone from then on, and lets it go as it closes.
        weak let asset = await read(url, of: film)
        guard asset != nil else { return }
        Task { [weak asset] in
            try? await Task.sleep(for: .seconds(600))
            held.removeAll { $0 === asset }
        }
    }

    /// Whether all of this film's index is here.
    static func has(_ film: RenamedFilm) -> Bool { held.contains { $0.isRead && films[$0.url] === film } }

    /// In the background, where iOS ends the app that takes the most memory first: only the latest stays.
    public static func shrink() { held = held.suffix(1) }

    private static func read(_ url: URL, of film: RenamedFilm?) async -> AVURLAsset? {
        let asset = AVURLAsset(url: url, options: [AVURLAssetHTTPUserAgentKey: KinofinInfo.agent])
        films[url] = film
        held = held.suffix(1) + [asset]
        let isRead = await withTaskCancellationHandler {
            (try? await asset.load(.isPlayable, .duration, .tracks)) != nil
        } onCancel: {
            // It would read on without its page. Once a player has it, that is who it reads for.
            Task { @MainActor in if open !== asset { asset.cancelLoading() } }
        }
        if !isRead { held.removeAll { $0 === asset } }
        return isRead ? asset : nil
    }

    /// Where Apple's player would find `copy`: an MP4 it plays as it is, on a line that carries it. nil for everything
    /// else, for a server only the relay reaches, and where mpv plays every film.
    /// `renamed`: where it finds a film it takes only under another name (`RenamedFilm`).
    static func address(
        of copy: PlayableCopy, on client: JellyfinClient, prefs: Preferences, renamed: URL? = nil
    ) -> URL? {
        guard let token = client.token, !ServerAccess.isGuarded(client.baseURL),
            CopyChoice.streamsSmoothly(copy, speed: prefs.streamRate(for: copy.serverID)) != false,
            prefs.engineSetting != .mpv,
            !TouchEngineChoice.prefersMPVForAudio(
                nightAudio: prefs.nightAudio, volumeBoost: prefs.volumeBoost, isHDR: copy.isHDR, method: .directPlay),
            // Whether it is an MP4 is asked below: a server lists every name of one.
            renamed != nil
                || !TouchEngineChoice.needsMPV(
                    container: "mp4", streams: copy.source.mediaStreams, audio: nil, av1: VTCapabilities.av1),
            let plays = PlaybackDecision.decide(
                copy.source, itemID: copy.itemID, baseURL: client.baseURL, token: token, renamed: renamed),
            plays.method == .directPlay
        else { return nil }
        return plays.url
    }

    /// The index goes with the first player that asks: a film that failed is opened anew.
    static func film(at url: URL) -> AVURLAsset {
        let read = held.last { $0.url == url }
        held.removeAll { $0.url == url }
        let film = read ?? AVURLAsset(url: url, options: [AVURLAssetHTTPUserAgentKey: KinofinInfo.agent])
        open = film
        return film
    }
}

extension AVURLAsset {
    fileprivate var isRead: Bool { if case .loaded = status(of: .tracks) { true } else { false } }
}
