import Foundation
import KinofinKit

/// Tells the serving server where a title is: Started, Progress and Stopped, in order. A Progress or Stopped report
/// the server can't take is handed on, to wait for it.
@MainActor package final class PlaybackReporter {
    package struct State {
        let position: Int64
        let playing: Bool
        let volume: Float
        let muted: Bool
        let tracks: TrackChoice

        package init(position: Int64, playing: Bool, volume: Float, muted: Bool, tracks: TrackChoice) {
            (self.position, self.playing, self.volume, self.muted, self.tracks) = (position, playing, volume, muted, tracks)
        }
    }

    /// What the player is doing now; nil once it is gone.
    package var state: () -> State? = { nil }
    /// After each Progress and Stopped report: where the session got to when the server didn't take it, which waits
    /// for the server; nil when it landed.
    package var reported: (StateChange.Kind?) async -> Void = { _ in }
    /// Where the title stood in each Progress report the server took. A download keeps it too: iOS may end the app under a
    /// film that was paused and never closed, and with no server the film started over.
    package var took: (Int64) -> Void = { _ in }

    /// Another once the server is found at another address.
    package var client: JellyfinClient
    private let copy: PlayableCopy
    private let item: BaseItem?
    private let session: PlaybackSession
    private var report: PlaybackReport?
    /// The report of the session a new one replaces, until `announce`.
    private var replaced: PlaybackReport?
    private var rules = PlayerPolicy.Progress()
    /// The newest of the reports that start and end a session: once closed, the last one.
    private(set) var boundary: Task<Void, Never>?
    private var ended = false
    /// A TV channel. One may have no live stream's ID.
    private var isLive: Bool { item?.type == .channel }
    /// A channel's newest Progress, until it is answered.
    private var progressing: Task<Void, Never>?
    private let defaults: UserDefaults
    /// Where playback stands still, and since when; nil while it plays.
    private var still: (at: Int64, since: Date)?
    /// The last position the server took.
    private var landed: Int64?
    /// A pause this long may have been watched on from elsewhere, so its position is old news: the regular reports stop,
    /// and any other asks the server first. The server ends a silent session by itself after five minutes more.
    nonisolated static let longPause: TimeInterval = 180
    /// Marks `DiagnosticsReport`'s note as this player's.
    private let noteID = UUID()

    package init(
        client: JellyfinClient, copy: PlayableCopy, item: BaseItem?, session: PlaybackSession, defaults: UserDefaults = .standard
    ) {
        (self.client, self.copy, self.item, self.session, self.defaults) = (client, copy, item, session, defaults)
    }

    /// A new play session: the report every later event updates. `announce` tells the server. The file's `bitrate`, the
    /// `limit` it was asked for under and why this player (`choice`) are for the diagnostics only.
    /// `liveStreamID`: a channel's, with each stream of it. The server then gives the tuner back when the app dies.
    package func begin(
        session: String, decision: PlaybackDecision, engine: Engine, streams: [MediaStream], position: Int64,
        playing: Bool, bitrate: Int? = nil, limit: Int? = nil, choice: String? = nil, liveStreamID: String? = nil
    ) {
        guard let now = state() else { return }
        // Copy and Share Diagnostics and a crash report say how the last title played; kept on disk so a crash can't
        // lose it. On the phone's first open the tracks aren't picked yet (`landed`); a stream change writes them.
        DiagnosticsReport.note(
            LastPlayback(
                engine: engine, method: decision.method, reasons: decision.reasons, container: copy.source.container,
                streams: streams, audio: now.tracks.audio, subtitle: now.tracks.subtitle, ticks: position,
                player: noteID, bitrate: bitrate, limit: limit, choice: choice), in: defaults)
        replaced = report
        report = PlayerPolicy.report(copy: copy, session: session, method: decision.method, position: position,
            playing: playing, volume: now.volume, muted: now.muted, tracks: now.tracks)
        report?.liveStreamID = liveStreamID
        report?.canSeek = !isLive
    }

    /// Ends the session `begin` replaced, where it was left, and starts the new one. Returns once both reports have
    /// gone, unless `waits` is false.
    /// `again`: it is the same stream, opened again for another track, and its session goes on.
    package func announce(leftAt ticks: Int64 = 0, waits: Bool = true, again: Bool = false) async {
        if again {
            replaced = nil
            return await progress()
        }
        let sending = cross(ending: replaced, at: ticks, starting: report)
        replaced = nil
        if waits { await sending.value }
    }

    /// `last` closed and this title plays on: what it still has to tell goes before anything of this one, or its Stopped
    /// report would end the session of the title that follows.
    package func follow(_ last: PlaybackReporter) { boundary = last.boundary }

    /// The title can't play, or play on. One that never opened has no note yet: the one there is about another title.
    /// `limit`: the bit rate the stream that failed was to stay under.
    package func noteFailed(_ why: String?, limit: Int?) {
        guard let now = state() else { return }
        let opened = DiagnosticsReport.lastPlay(in: defaults).flatMap { $0.player == noteID ? $0 : nil }
        var play = opened ?? LastPlayback(
            container: copy.source.container, streams: copy.source.mediaStreams, audio: now.tracks.audio,
            subtitle: now.tracks.subtitle, ticks: now.position, player: noteID, bitrate: copy.source.bitrate)
        (play.limit, play.failure) = (limit, why ?? "no error given")
        DiagnosticsReport.note(play, in: defaults)
    }

    /// Closed on purpose: the next crash report shouldn't blame this title.
    package func noteClosed() { DiagnosticsReport.noteClosed(by: noteID, in: defaults) }

    /// The last report, on its way; nil when no session is open. Nothing is sent after it.
    package func end(at ticks: Int64) -> Task<Void, Never>? {
        ended = true
        return leave(at: ticks)
    }

    /// The last report of a channel that is let go while its player stays: the next `begin` and `announce` go on from
    /// here. Its task belongs into `LivePlayback.letGo(after:)`. nil when no session is open.
    package func leave(at ticks: Int64) -> Task<Void, Never>? {
        guard let last = report else { return nil }
        report = nil
        return cross(ending: last, at: ticks, starting: nil)
    }

    /// Before a channel's next stream begins, with the old one's player closed. The server's converter reads until it
    /// hears that its session has ended, from the provider itself where the channel isn't shared, and a provider may
    /// allow one line at a time: the next stream was refused, and the third in a minute said that there is no signal.
    /// The line is free after a third of a second. The answer takes almost two (10.11, 12.4), so nobody waits for that.
    package func freeLine(of source: MediaSource?) async {
        guard source?.isShared != true, report?.playMethod != .directPlay else { return }
        _ = leave(at: 0)
        // Also the one of a change that this one overtook.
        _ = await boundary?.value(within: .seconds(1), cancelling: false)
    }

    /// A report asked for while one is on its way goes once that one has landed, with the state then: a drag's seeks or
    /// a volume slide send two, not one per step. `regular`: the one every few seconds, which a long pause ends.
    package func progress(regular: Bool = false) async {
        if let now = state() { noteStill(now) }
        if regular, let still, pausedLong(at: still.at) != nil { return }
        guard !ended, rules.begin(session: report?.playSessionID) else { return }
        defer { rules.end() }
        repeat {
            guard !ended, let report, let now = state() else { return }
            let updated = PlayerPolicy.update(report, position: now.position, playing: now.playing, volume: now.volume,
                muted: now.muted, tracks: now.tracks)
            self.report = updated
            if isLive {
                // For Stopped to wait for, whoever asked for this one and was called off.
                let sending = Task { _ = await send(.progress(updated), updated) }
                progressing = sending
                await sending.value
            } else {
                await send(.progress(updated), updated)
            }
        } while rules.next(session: report?.playSessionID)
    }

    private func noteStill(_ now: State) {
        if now.playing {
            still = nil
        } else if still.map({ abs($0.at - now.position) >= PlaybackClock.tick }) ?? true {
            still = (now.position, session.now())
        }
    }

    /// Since when playback has stood still at `ticks`, once that is a long pause. Never for a channel: its position is
    /// always 0, and the server ends one it hears nothing of.
    private func pausedLong(at ticks: Int64) -> Date? {
        guard !isLive, let still, abs(still.at - ticks) < PlaybackClock.tick,
            session.now().timeIntervalSince(still.since) >= Self.longPause
        else { return nil }
        return still.since
    }

    /// What a session that got to `ticks` leaves on the server: nothing, a position, or watched.
    package func watched(at ticks: Int64, on date: Date = Date()) -> StateChange.Kind? {
        PlayerPolicy.watched(ticks: ticks, item: item, copy: copy, credits: session.creditsTicks, at: date)
    }

    private func cross(ending old: PlaybackReport?, at ticks: Int64, starting next: PlaybackReport?) -> Task<Void, Never> {
        rules.announcedSession = nil
        let sending = Task { [previous = boundary, progressing] in
            await previous?.value
            // Arriving after Stopped, a Progress makes the channel play again on the server, and the end of the socket
            // then counts this viewer out a second time.
            await progressing?.value
            var movedOn = false
            if var old {
                (old.positionTicks, old.isPaused) = (ticks, true)
                // With it the server counts this viewer out, and the Close does so again: somebody else watching the
                // same channel would lose the picture.
                old.liveStreamID = nil
                movedOn = await send(.stopped(old), old)
            }
            if let next {
                // Best effort: a Progress report follows. Not when the title moved on elsewhere during a long pause:
                // until Jellyfin 12, Started marks one finished there unwatched again.
                if !movedOn { try? await client.report(.started(next)) }
                if report?.playSessionID == next.playSessionID { rules.announcedSession = next.playSessionID }
            }
        }
        boundary = sending
        return sending
    }

    /// Whether the title was played elsewhere since `paused`, while it stood still here at `ticks`.
    private func movedOn(since paused: Date, from ticks: Int64, itemID: String) async throws -> Bool {
        let now = try await client.userData(itemID: itemID)
        // In Double: a server's numbers can be anything.
        guard abs(Double(now.playbackPositionTicks) - Double(ticks)) >= Double(PlaybackClock.tick) else { return false }
        // Past 90% the server keeps only that the title was watched: its answer to this position, not news. Its Trakt
        // plugin counts the stop, or the server's own when it ends the silent session, within ten minutes: not both.
        if now.played, now.playbackPositionTicks == 0, session.now().timeIntervalSince(paused) < Self.longPause + 600,
            case .progress(_, _, finished: true)? = PlayerPolicy.watched(
                ticks: ticks, item: item, copy: copy, credits: nil, at: paused)
        {
            return false
        }
        // The server took this position and has another now: moved since, whatever its clock says. One that never got
        // through goes by when the title last played, as the queue's do (`syncPosition`).
        if let landed, abs(landed - ticks) < PlaybackClock.tick { return true }
        return now.lastPlayedDate.map { $0 > paused } ?? false
    }

    /// True when the title moved on elsewhere during a long pause here: the position isn't sent then.
    @discardableResult private func send(_ event: PlaybackEvent, _ sent: PlaybackReport) async -> Bool {
        let paused = pausedLong(at: sent.positionTicks)
        let waiting = watched(at: sent.positionTicks, on: paused ?? Date())
        var movedOn = false
        func current() -> Bool {
            if case .progress = event { return !ended && rules.announcedSession == sent.playSessionID }
            return true
        }
        do {
            if let paused {
                movedOn = try await self.movedOn(since: paused, from: sent.positionTicks, itemID: sent.itemID)
            }
            if !movedOn {
                try await client.report(event)
                landed = sent.positionTicks
                // Closed meanwhile, the last place is written already.
                if case .progress = event, current() { took(sent.positionTicks) }
                // Jellyfin calls a title watched from 90%. Left in credits that start earlier it is watched too, as it
                // is when the report waits. Not marked again when the server did: its Trakt plugin counts each mark.
                if ended, case .stopped = event, case .progress(_, _, finished: true)? = waiting,
                    (try? await client.userData(itemID: sent.itemID))?.played != true
                {
                    try await client.setPlayed(true, itemID: sent.itemID)
                }
            } else if case .stopped(var over) = event {
                // Left open, the session would be ended by the server, which saves this position as it does.
                over.failed = true
                try await client.report(.stopped(over))
            }
            if current() { await reported(nil) }
        } catch {
            // A Progress report cut off by closing fails as unreachable too (URLError.cancelled); queueing it would
            // replay an older position after the Stopped one's. A Stopped report always waits.
            if case .progress = event, Task.isCancelled || !current() { return movedOn }
            // Whatever the answer was, it waits: Jellyfin takes a report even of a title it no longer has, so a refusal is
            // about the sign-in, the account's hours or a proxy in front, and passes. With too little watched to keep, what
            // waits already stays: a film finished with no server lost its tick when it was opened again for a moment.
            if let waiting { await reported(waiting) }
        }
        return movedOn
    }
}
