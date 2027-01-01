import Foundation

/// One player's hold on one channel. What is still owed to a server outlives it, by `serverID`.
///
/// Every opening takes a tuner in somebody's house, and one that is never closed stays taken until their server starts
/// again: there is one Close for each opening sent, also when nobody waits for its answer anymore.
@MainActor public final class ChannelTuner {
    public typealias Stream = (info: PlaybackInfo, source: MediaSource, decision: PlaybackDecision)
    private typealias Answer = Result<PlaybackInfo, JellyfinError>

    /// Set again when the server is found elsewhere.
    public var client: JellyfinClient
    /// While it is held.
    public private(set) var liveStreamID: String?

    private let channelID: String
    private let patience: Duration
    /// How long the server may take over a Close before the next channel goes on without it. The shorter waits are parts
    /// of it, so that a test shortens them all at once.
    var courtesy: Duration
    private let debt: Debt
    /// On its way. It becomes `liveStreamID`, unless it is let go first.
    private var opening: Task<Answer, Never>?
    /// How often the channel was let go. A `tune` that finds it changed after a wait sends nothing more.
    private var timesLeft = 0
    /// How often an opening ended. Its ID is the same each time, so that alone doesn't tell one from the next.
    private var timesOpened = 0
    /// How often `tune` was called.
    private var calls = 0
    /// What the last letting go still does.
    private var leaving: Task<Void, Never>?

    public init(
        client: JellyfinClient, serverID: String, channelID: String, patience: Duration = .seconds(30),
        courtesy: Duration = .seconds(5)
    ) {
        self.client = client
        self.channelID = channelID
        self.patience = patience
        self.courtesy = courtesy
        // Try Again makes a new tuner: it has to know what the one before still owes.
        debt = Self.debts[serverID] ?? Debt()
        Self.debts[serverID] = debt
    }

    /// Opens the channel, or asks again for the one held. Throws CancellationError when `letGo` came before its answer.
    /// A caller that is called off gets one too. The channel stays held then: only `letGo` closes it.
    public func tune(
        for engine: Engine, airPlay: Bool = false, limit: Int? = nil, baseURL: URL
    ) async throws -> Stream {
        calls += 1
        let (visit, call) = (timesLeft, calls)
        let end = ContinuousClock.now + patience
        let converting = engine != .mpv || airPlay || limit != nil
        let profile = DeviceProfile.channel(for: engine, airPlay: airPlay, maxBitrate: limit)
        var wasRefused = false
        // Around again whenever a wait may have let another call open, close or lose the channel.
        while true {
            try check(visit)
            guard ContinuousClock.now < end else { try await giveUp(visit, call) }
            // Its ID would be the same as a second one's, and where the server keeps no copy, the Close for the one
            // would shut the other.
            if opening == nil, liveStreamID == nil, let abandoned {
                debt.abandoned[abandoned] = nil
                opening = abandoned
            }
            if let opening {
                if await answer(of: opening, until: end) == nil { try await giveUp(visit, call) }
                continue
            }
            var info: PlaybackInfo
            if let held = liveStreamID {
                let opened = timesOpened
                let answer = await ask(held, profile, converting: converting).value(within: end - .now)
                try check(visit)
                switch answer {
                case .success(let said): info = said
                case .failure(.server(status: 500)), .failure(.server(status: 404)):
                    // The server has forgotten it: 10.10 says so with a 404, the later ones with a 500. Another call may
                    // have opened it again since, or be about to.
                    if opened == timesOpened, liveStreamID != nil {
                        // It counts this channel from nothing again. What another one lost it may still hold: it also
                        // forgets a single channel, one that it closed by itself.
                        debt.lost[channelID] = nil
                        release()
                    }
                    continue
                case .failure(let error): throw error
                case nil: try await giveUp(visit, call)
                }
                // The same ID can be a later opening's, and this answer's session the forgotten one's.
                guard liveStreamID == held, timesOpened == opened else { continue }
            } else {
                try await settle(visit, until: end)
                guard opening == nil, liveStreamID == nil, abandoned == nil else { continue }
                let began = ContinuousClock.now
                let sent = ask(nil, profile, converting: converting)
                opening = sent
                let answer = await answer(of: sent, until: end)
                try check(visit)
                switch answer {
                case .success(let said): info = said
                case .failure(.server(status: 500)) where !wasRefused && ContinuousClock.now - began < courtesy:
                    // A provider with one line needs a moment after the channel before.
                    wasRefused = true
                    try? await Task.sleep(for: courtesy * 0.4)
                    continue
                case .failure(let error): throw error
                case nil: try await giveUp(visit, call)
                }
                guard liveStreamID == info.mediaSources.first?.liveStreamID else { continue }
            }
            // A playlist that mpv could open as it is has no address the server serves. 10.11 offers the converted one
            // only when asked for nothing else, 12.4 at once. Without an ID the question would open it a second time.
            if !converting, let source = info.mediaSources.first, source.container == "hls", !source.offersPlaylist,
                let held = liveStreamID
            {
                let opened = timesOpened
                // The first answer may have come in the last second, and this one takes no time.
                let answer = await ask(held, profile, converting: true).value(within: max(end - .now, courtesy))
                try check(visit)
                guard let answer else { try await giveUp(visit, call) }
                info = try answer.get()
                guard liveStreamID == held, timesOpened == opened else { continue }
            }
            return try stream(info, for: engine, converting: converting, baseURL: baseURL)
        }
    }

    /// Closes it, also one still on its way. Returns at once; the task ends when nothing more can be done.
    /// `stopped`: the player's last report, which goes first because it ends a conversion.
    @discardableResult public func letGo(after stopped: Task<Void, Never>? = nil) -> Task<Void, Never> {
        timesLeft += 1
        return release(after: stopped)
    }

    /// `letGo` for a channel that the calls to `tune` still want.
    @discardableResult private func release(after stopped: Task<Void, Never>? = nil) -> Task<Void, Never> {
        let (held, opening) = (liveStreamID, opening)
        // The one before may still have its Close on the way, and the app's socket has to outlive that.
        guard held != nil || opening != nil else { return leaving ?? Task {} }
        (liveStreamID, self.opening) = (nil, nil)
        // On the list from this moment on: a `tune` in the same one has to find it.
        let owed = held.map { owe($0, after: stopped) } ?? []
        var closing: Task<[Close], Never>?
        if let opening {
            let late = Task { () -> [Close] in
                let id = (try? await opening.value.get())?.mediaSources.first?.liveStreamID
                // Taken over by a later `tune`, it is that one's to close.
                guard debt.abandoned.removeValue(forKey: opening) != nil, let id else { return [] }
                return owe(id, after: stopped)
            }
            debt.abandoned[opening] = (channelID, late)
            closing = late
        }
        let leaving = Task { [closing] in
            let closes = owed + (await closing?.value ?? [])
            // Again after 2, 5 and 10 seconds. What didn't arrive then waits for the next channel on this server.
            for wait in [0, 0.4, 1, 2] where closes.contains(where: \.isOwed) {
                try? await Task.sleep(for: courtesy * wait)
                for sent in closes.filter(\.isOwed).map({ $0.send(client) }) { _ = await sent.value }
            }
        }
        self.leaving = leaving
        return leaving
    }

    /// The Close for `id`, and one for each opening of this channel that was lost.
    private func owe(_ id: String, after stopped: Task<Void, Never>?) -> [Close] {
        let lost = debt.lost.removeValue(forKey: channelID) ?? 0
        // Stopped can take 2 to 5 seconds.
        let closes = (0...lost).map { _ in Close(id: id, debt: debt, after: stopped, atMost: courtesy / 5) }
        debt.closes += closes
        return closes
    }

    /// This channel's opening that was let go before its answer.
    private var abandoned: Task<Answer, Never>? {
        debt.abandoned.first { $0.value.channelID == channelID }?.key
    }

    private func check(_ visit: Int) throws {
        if visit != timesLeft || Task.isCancelled { throw CancellationError() }
    }

    /// Nothing came in time. A late answer is closed. A newer call may already have what this one waited for.
    private func giveUp(_ visit: Int, _ call: Int) async throws -> Never {
        try check(visit)
        if call == calls { release() }
        let isThere = (try? await client.publicInfo()) != nil
        try check(visit)
        throw isThere ? JellyfinError.server(status: 504) : .unreachable
    }

    /// Opens the channel without an ID, asks about the one held with it. In a task of its own: called off, the server
    /// would open it all the same, and nobody would know what to close.
    private func ask(_ held: String?, _ profile: DeviceProfile, converting: Bool) -> Task<Answer, Never> {
        Task {
            let answer: Answer
            do {
                answer = .success(
                    try await client.channelInfo(
                        channelID: channelID, liveStreamID: held, profile: profile, converting: converting))
            } catch {
                let isSent = !(error is NotSent)
                let error = error as? JellyfinError ?? .unreachable
                answer = .failure(error)
                // The server may have opened it all the same, also after a proxy waited no longer. Not a 502 or 503: a
                // proxy says those for as long as the server is starting, and one Close too many for each would take the
                // channel from other viewers.
                let unsure = [.unreachable, .decoding, .server(status: 504), .server(status: 524)].contains(error)
                if held == nil, isSent, unsure { debt.lost[channelID, default: 0] += 1 }
            }
            return answer
        }
    }

    /// The answer of an opening, which is held from then on unless it was let go. nil when it takes longer than `end`.
    private func answer(of opening: Task<Answer, Never>, until end: ContinuousClock.Instant) async -> Answer? {
        guard let answer = await opening.value(within: end - .now, cancelling: false) else { return nil }
        if self.opening == opening {
            self.opening = nil
            timesOpened += 1
            liveStreamID = (try? answer.get())?.mediaSources.first?.liveStreamID
        }
        return answer
    }

    /// What is owed to the server goes before the next opening: a channel's ID is the same each time, so a Close that
    /// arrives late could shut the one just opened, and a provider may allow one line. One still without an answer after
    /// `courtesy` waits at the server, where the opening then waits behind it. Sent again, it would count twice.
    private func settle(_ visit: Int, until end: ContinuousClock.Instant) async throws {
        let limit = min(end, .now + courtesy)
        while !debt.closes.isEmpty || !debt.abandoned.isEmpty, ContinuousClock.now < limit {
            // One on its way may be going to where the server was before, and gets a second try.
            for sent in debt.closes.compactMap(\.sending) {
                _ = await sent.value(within: limit - .now, cancelling: false)
            }
            try check(visit)
            var failure: JellyfinError?
            for sent in debt.closes.map({ $0.send(client) }) {
                if let said = await sent.value(within: limit - .now, cancelling: false) { failure = said ?? failure }
            }
            try check(visit)
            if let failure { throw failure }
            for closing in debt.abandoned.values.map(\.closing) {
                _ = await closing.value(within: limit - .now, cancelling: false)
            }
            try check(visit)
        }
    }

    private func stream(
        _ info: PlaybackInfo, for engine: Engine, converting: Bool, baseURL: URL
    ) throws -> Stream {
        guard var source = info.mediaSources.first else { throw JellyfinError.server(status: 500) }
        if converting || source.container == "hls", source.offersPlaylist {
            source.supportsDirectPlay = false
            if let decision = PlaybackDecision.decide(
                source, itemID: channelID, baseURL: baseURL, token: client.token ?? "", mpv: true)
            {
                return (info, source, decision)
            }
        }
        // As it is, whatever `supportsDirectPlay` says, which is wrong once a tuner has a limit. Also for an account that
        // may not convert.
        let query = [
            URLQueryItem(name: "ApiKey", value: client.token),
            liveStreamID.map { URLQueryItem(name: "liveStreamId", value: $0) },
        ]
        guard engine == .mpv, source.container != "hls",
            let url = JellyfinClient.streamURL(
                baseURL: baseURL, itemID: channelID, sourceID: source.id, query: query.compactMap(\.self))
        else { throw JellyfinError.server(status: 500) }
        return (info, source, PlaybackDecision(url: url, method: .directPlay))
    }

    /// By server, for as long as the app runs.
    private static var debts: [String: Debt] = [:]

    /// What is owed to one server.
    @MainActor private final class Debt {
        /// Those that didn't arrive yet or have no answer.
        var closes: [Close] = []
        /// The openings let go before their answer, and what then closes each.
        var abandoned: [Task<Answer, Never>: (channelID: String, closing: Task<[Close], Never>)] = [:]
        /// How many openings of a channel ended without an ID, though the server may have opened it. The ID is known only
        /// once it is opened again.
        var lost: [String: Int] = [:]
    }

    /// One Close, owed until it has arrived.
    @MainActor private final class Close {
        private let id: String
        private unowned let debt: Debt
        private var stopped: Task<Void, Never>?
        private let atMost: Duration
        private(set) var sending: Task<JellyfinError?, Never>?
        var isOwed: Bool { debt.closes.contains { $0 === self } }

        /// `stopped` goes first, but isn't waited for longer than `atMost`.
        init(id: String, debt: Debt, after stopped: Task<Void, Never>?, atMost: Duration) {
            self.id = id
            self.debt = debt
            self.stopped = stopped
            self.atMost = atMost
        }

        /// Sends it, unless it is on its way already. Gives back why it surely didn't arrive, or nil: the server has it.
        /// Without an answer that isn't sure, and a second one could take the channel from another viewer.
        func send(_ client: JellyfinClient) -> Task<JellyfinError?, Never> {
            if let sending { return sending }
            let sending = Task { () -> JellyfinError? in
                _ = await stopped?.value(within: atMost, cancelling: false)
                stopped = nil
                var failure: JellyfinError?
                do { try await client.closeLiveStream(id) } catch is NotSent {
                    failure = .unreachable
                } catch JellyfinError.untrustedCertificate {
                    failure = .untrustedCertificate
                } catch {}
                self.sending = nil
                if failure == nil { debt.closes.removeAll { $0 === self } }
                return failure
            }
            self.sending = sending
            return sending
        }
    }
}

extension MediaSource {
    fileprivate var offersPlaylist: Bool { transcodingURL?.contains(".m3u8") == true }
}
