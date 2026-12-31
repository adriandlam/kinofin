import Foundation
import Network
import Security

extension JellyfinClient {
    /// The players' way to a server they can't ask themselves; nil for every other, as nearly all are.
    package func makeRelay() -> ServerRelay? { ServerAccess.isGuarded(baseURL) ? ServerRelay(to: baseURL) : nil }
}

/// The players' way to a server that needs a header or shows a certificate of its own: AVPlayer has no public way to be
/// given either, and FFmpeg takes its headers along to whatever host a redirect names. It listens on this device only,
/// for as long as the film, and passes each GET on with what the server needs. An answer goes on as it came, but for its
/// cookies: Jellyfin's playlists name their parts by relative address, so those come through here too.
/// The way to any server, too, for a film Apple's player takes only under another name (`RenamedFilm`).
package actor ServerRelay {
    package nonisolated let base: URL
    /// In every address, and new for every film: no other app or web page can use the relay without it.
    private let key = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()
    private let queue = DispatchSerialQueue(label: "com.kinofin.relay")
    package nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private(set) var listener: NWListener?
    /// Kept, so that a title paused while iOS took the socket plays on from the address it has.
    private var port = NWEndpoint.Port.any
    private var opening: Task<URL?, Never>?
    private var knocked: AsyncStream<Bool>.Continuation?
    private var passages: [ObjectIdentifier: Passage] = [:]
    private var ended = false

    /// Where in the one film that comes through its picture is called "hev1", for it to go on as "hvc1".
    private let tag: Int64?

    package init(to base: URL, renaming tag: Int64? = nil) { (self.base, self.tag) = (base, tag) }

    /// What stands in for the server's own address, or nil when nothing could listen. Asked for again before a paused
    /// title plays on: iOS takes a suspended app's listening socket away and may not say so (TN2277).
    package func route() async -> URL? {
        if let opening { return await opening.value }
        let work = Task { await answers() ? here : await listen() }
        opening = work
        defer { opening = nil }
        return await work.value
    }

    /// The film is over: nothing listens any more, and what was still on its way breaks off.
    package func stop() {
        ended = true
        listener?.cancel()
        listener = nil
        for passage in passages.values { passage.close() }
    }

    private var here: URL? { URL(string: "http://127.0.0.1:\(port.rawValue)/\(key)") }

    /// Whether a stream comes through a relay. A server of the person's own on this device has no such key.
    package static func made(_ url: URL) -> Bool {
        url.host() == "127.0.0.1" && url.pathComponents.dropFirst().first?.wholeMatch(of: /[0-9a-f]{32}/) != nil
    }

    /// Whether what connects to the port still comes in here: only a knock tells. Another app may have the port by now,
    /// which lets the knock in and says nothing.
    private func answers() async -> Bool {
        guard listener != nil else { return false }
        let (heard, report) = AsyncStream<Bool>.makeStream()
        knocked = report
        let knock = NWConnection(host: .ipv4(.loopback), port: port, using: .tcp)
        knock.stateUpdateHandler = {
            switch $0 {
            case .waiting, .failed: report.yield(false)
            default: break
            }
        }
        knock.start(queue: queue)
        let limit = Task {
            try? await Task.sleep(for: .seconds(1))
            report.yield(false)
        }
        defer {
            knocked = nil
            limit.cancel()
            knock.cancel()
        }
        return await heard.first { _ in true } ?? false
    }

    /// On the port it had, and only when that is taken on another.
    private func listen() async -> URL? {
        listener?.cancel()
        listener = nil
        for port in port == .any ? [port] : [port, .any] where !ended {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
            // The connections it had there may still be winding down.
            parameters.allowLocalEndpointReuse = port != .any
            guard let listener = try? NWListener(using: parameters) else { continue }
            let (states, report) = AsyncStream<Bool>.makeStream()
            listener.stateUpdateHandler = { [weak self, weak listener] in
                switch $0 {
                case .ready: report.yield(true)
                case .waiting, .cancelled: report.yield(false)
                case .failed:
                    report.yield(false)
                    self?.assumeIsolated { $0.lost(listener) }
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] player in self?.assumeIsolated { $0.accept(player) } }
            listener.start(queue: queue)
            if await states.first(where: { _ in true }) == true, !ended, let opened = listener.port {
                (self.listener, self.port) = (listener, opened)
                return here
            }
            listener.cancel()
        }
        return nil
    }

    /// iOS did say that the socket is gone: open again before a player asks.
    private func lost(_ gone: NWListener?) {
        guard let gone, gone === listener else { return }
        listener = nil
        Task { await route() }
    }

    private func accept(_ player: NWConnection) {
        knocked?.yield(true)
        let passage = Passage(from: player, to: base, key: key, renaming: tag, on: queue)
        let id = ObjectIdentifier(passage)
        passages[id] = passage
        passage.start { [weak self] in self?.assumeIsolated { $0.passages[id] = nil } }
    }

    /// A player's request as the server should see it: its own path and Host, and the headers it needs. nil for anything
    /// but a GET or HEAD under this relay's key.
    static func rewritten(_ head: String, key: String, base: URL, headers: [ServerHeader]) -> String? {
        var lines = head.components(separatedBy: "\r\n")
        let request = lines.removeFirst().split(separator: " ")
        guard request.count == 3, request[0] == "GET" || request[0] == "HEAD", request[1].hasPrefix("/\(key)/")
        else { return nil }
        // The device keeps cookies by host, and every relay's is 127.0.0.1: one here may be another server's. A body
        // would be read as the next request.
        let dropped = Set(
            headers.map { $0.name.lowercased() } + ["host", "cookie", "content-length", "transfer-encoding"])
        lines.removeAll { dropped.contains($0.prefix { $0 != ":" }.trimmingCharacters(in: .whitespaces).lowercased()) }
        let address = base.absoluteString.split(separator: "/", maxSplits: 2)  // "https:", "host:port", "path"
        let prefix = address.count > 2 ? "/" + address[2] : ""
        let first = ["\(request[0]) \(prefix)\(request[1].dropFirst(key.count + 1)) HTTP/1.1", "Host: \(address[1])"]
        return (first + headers.map { "\($0.name): \($0.value)" } + lines).joined(separator: "\r\n") + "\r\n\r\n"
    }

    /// Leaves the cookies out of an answer. The one Cloudflare Access sends back lets in whoever has it, as the header it
    /// was given for does, and AVPlayer would keep it in a file (measured).
    struct CookieFilter {
        /// The head so far; nil in a body, which goes on as it is.
        private var head: Data?

        /// What comes next is an answer's head.
        var waits: Bool { head != nil }

        /// A request has gone out, and no player asks for the next thing before it has all of the last: what comes now is
        /// an answer's head.
        mutating func begin() { head = head ?? Data() }

        /// What goes on to the player; nil while more of the head is to come.
        mutating func pass(_ piece: Data) -> Data? {
            guard let begun = head else { return piece }
            let all = begun + piece
            head = nil
            guard let end = all.range(of: Data("\r\n\r\n".utf8)) else {
                // Too long for a head, or none at all: nothing is held back for it.
                guard all.count < 65536, Data("HTTP/1.".utf8).starts(with: all.prefix(7)) else { return all }
                head = all
                return nil
            }
            // Latin-1 gives every byte back as it was.
            let kept = String(data: all[..<end.lowerBound], encoding: .isoLatin1)?.components(separatedBy: "\r\n")
                .filter { !$0.lowercased().hasPrefix("set-cookie") }.joined(separator: "\r\n").data(using: .isoLatin1)
            return (kept ?? all[..<end.lowerBound]) + all[end.lowerBound...]
        }
    }

    /// Changes the name of a film's picture as it comes by: "hev1", at `tag`, to "hvc1".
    struct Renaming {
        let tag: Int64
        /// Where in the film the next byte lies; nil in an answer that isn't the film.
        private var place: Int64?

        init(tag: Int64) { self.tag = tag }

        /// `begins`: the piece has an answer's head in front. False where the answer isn't what the film's index promised:
        /// passed on under its own name, the film would play its sound over a black picture. The player hears of a
        /// connection that ends instead.
        mutating func pass(_ piece: inout Data, begins: Bool) -> Bool {
            var body = piece.startIndex
            if begins {
                guard let end = piece.range(of: Data("\r\n\r\n".utf8)) else { return false }
                body = end.upperBound
                let head = String(decoding: piece[..<end.lowerBound], as: UTF8.self).lowercased()
                let status = head.split(separator: " ").dropFirst().first ?? ""
                place = nil
                if status.hasPrefix("206") {
                    guard let from = head.firstMatch(of: /\r\ncontent-range: *bytes (\d{1,15})-/) else { return false }
                    place = Int64(from.1)
                } else if status.hasPrefix("2") {
                    place = 0
                } else if status.hasPrefix("3"), !status.hasPrefix("304") {
                    // Sent on, the player would ask there itself from now on. "Not modified" is no such answer: a small
                    // film it has kept, as it came from here.
                    return false
                }
            }
            guard let from = place else { return true }
            let count = Int64(piece.endIndex - body)
            place = from + count
            for (at, (old, new)) in zip(tag..., zip("hev1".utf8, "hvc1".utf8)) where from..<from + count ~= at {
                guard piece[body + Int(at - from)] == old else { return false }
                piece[body + Int(at - from)] = new
            }
            return true
        }
    }

    /// One connection from a player and the one to the server it is passed on to. Everything runs on the relay's queue.
    private final class Passage: @unchecked Sendable {
        private let player: NWConnection
        private let server: NWConnection
        private let base: URL
        private let key: String
        private let queue: DispatchQueue
        private var head = Data()
        private var cookies = CookieFilter()
        private var closed: () -> Void = {}

        private var renaming: Renaming?

        init(from player: NWConnection, to base: URL, key: String, renaming tag: Int64?, on queue: DispatchQueue) {
            (self.player, self.base, self.key, self.queue) = (player, base, key, queue)
            renaming = tag.map { Renaming(tag: $0) }
            let host = base.host() ?? ""
            let tcp = NWProtocolTCP.Options()
            (tcp.noDelay, tcp.connectionTimeout) = (true, 10)
            let tls = NWProtocolTLS.Options()
            // Without a certificate the person trusted, the system's own check stays.
            if let trusted = ServerAccess.trusted(at: base) {
                sec_protocol_options_set_verify_block(
                    tls.securityProtocolOptions,
                    { _, trust, done in
                        let trust = sec_trust_copy_ref(trust).takeRetainedValue()
                        SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString))
                        done(ServerCertificate(trust)?.fingerprint == trusted || SecTrustEvaluateWithError(trust, nil))
                    }, queue)
            }
            let isSecure = base.scheme?.lowercased() == "https"
            server = NWConnection(
                host: .init(host), port: .init(integerLiteral: UInt16(base.port ?? (isSecure ? 443 : 80))),
                using: NWParameters(tls: isSecure ? tls : nil, tcp: tcp))
        }

        func start(closed: @escaping () -> Void) {
            self.closed = closed
            server.stateUpdateHandler = { [self] in
                switch $0 {
                case .ready: answer()
                // Nothing to wait for: the player and the session above it know when to ask again.
                case .waiting, .failed: close()
                default: break
                }
            }
            // Wi-Fi was left behind: over at once, as for any request of the app's, and the next one takes the new way.
            server.viabilityUpdateHandler = { [self] viable in if !viable { close() } }
            player.stateUpdateHandler = { [self] in if case .failed = $0 { close() } }
            player.start(queue: queue)
            ask()
        }

        /// The player gets an orderly end, whatever the reason, and before it all that was read so far: by the answer's
        /// length it knows half a film from all of it. A reset (`forceCancel`) cuts off what a slow player hasn't read yet,
        /// and 4 in 100 got lost among the data on its way (measured), which left the player waiting for a minute. The
        /// server is sent nothing but requests: its reset arrives, and it stops at once.
        func close() {
            (player.stateUpdateHandler, server.stateUpdateHandler, server.viabilityUpdateHandler) = (nil, nil, nil)
            player.cancel()
            server.forceCancel()
            closed()
            closed = {}
        }

        /// Heads only: a GET or HEAD has no body, so what follows one is the next. The headers are read each time: one
        /// edited while a title plays counts from the next request.
        private func ask() {
            player.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, done, error in
                head += data ?? Data()
                while let end = head.range(of: Data("\r\n\r\n".utf8)) {
                    let theirs = String(decoding: head[..<end.lowerBound], as: UTF8.self)
                    guard
                        let request = ServerRelay.rewritten(
                            theirs, key: key, base: base, headers: ServerAccess.headers(at: base))
                    else { return close() }
                    // Not before a request with the key: a knock, or another app's, never reaches the server.
                    if case .setup = server.state { server.start(queue: queue) }
                    server.send(content: Data(request.utf8), completion: .idempotent)
                    cookies.begin()
                    head = Data(head[end.upperBound...])
                }
                if done || error != nil || head.count > 65536 { close() } else { ask() }
            }
        }

        /// The next piece is read once this one is gone: a player that stops reading stops the server too.
        private func answer() {
            server.receive(minimumIncompleteLength: 1, maximumLength: 1 << 18) { [self] data, _, done, error in
                guard let data, !data.isEmpty else { return close() }
                let isOver = done || error != nil
                let begins = cookies.waits
                guard var piece = cookies.pass(data) else { return isOver ? close() : answer() }
                guard renaming?.pass(&piece, begins: begins) != false else { return close() }
                player.send(
                    content: piece,
                    completion: .contentProcessed { [self] failed in
                        if isOver || failed != nil { close() } else { answer() }
                    })
            }
        }
    }
}
