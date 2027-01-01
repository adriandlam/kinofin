import CryptoKit
import Foundation
import KinofinKit
import Network
import Security

/// A small https server on this device with a certificate no authority signed, for what `StubServer` can't show: trust,
/// and everything a player does over a real connection. It keeps what it was asked.
public final class SecureStubServer: @unchecked Sendable {
    /// Its certificate is for "one.example" or "two.example".
    public enum Identity: String, Sendable {
        case one, two

        /// What `ServerAccess` trusts.
        public var fingerprint: String {
            SHA256.hash(data: Data(base64Encoded: SecureStubServer.made[self]!.certificate)!)
                .map { String(format: "%02x", $0) }.joined()
        }
    }

    public struct Request: Sendable {
        public let method: String
        /// With its query, as it came.
        public let path: String
        public let lines: [String]
        /// What the server showed on that connection.
        public let certificate: Identity
        public fileprivate(set) var body = Data()

        public func value(_ name: String) -> String? {
            lines.first { $0.lowercased().hasPrefix(name.lowercased() + ":") }
                .map { $0.dropFirst(name.count + 1).trimmingCharacters(in: .whitespaces) }
        }
    }

    /// What a path holds. Read a piece at a time, so a film of any size costs no memory.
    public struct File: Sendable {
        public let count: Int
        public let type: String
        public let read: @Sendable (Range<Int>) -> Data
        /// The server hangs up after it, as some proxies do after every answer.
        public var isLast = false

        /// `pace`: how long each 256 KB takes.
        public init(_ data: Data, type: String = "application/octet-stream", pace: TimeInterval = 0) {
            (count, self.type) = (data.count, type)
            read = {
                if pace > 0 { Thread.sleep(forTimeInterval: pace) }
                return data.subdata(in: $0)
            }
        }

        /// Silence for any player, that long and 192 KB a second: far more than one reads ahead.
        public init(silence seconds: Int) {
            let sound = seconds * 192_000
            var head = Data("RIFF".utf8)
            func add(_ number: some FixedWidthInteger) {
                withUnsafeBytes(of: number.littleEndian) { head.append(contentsOf: $0) }
            }
            add(UInt32(sound + 36))
            head += Data("WAVEfmt ".utf8)
            add(UInt32(16))
            add(UInt16(1))
            add(UInt16(2))
            add(UInt32(48_000))
            add(UInt32(192_000))
            add(UInt16(4))
            add(UInt16(16))
            head += Data("data".utf8)
            add(UInt32(sound))
            (count, type) = (head.count + sound, "audio/wav")
            read = { [head] range in
                let own = range.clamped(to: 0..<head.count)
                return head.subdata(in: own) + Data(count: range.count - own.count)
            }
        }

        /// Bytes that say where they are: a piece from the wrong place doesn't match. `pace`: how long each 256 KB takes.
        public init(patternOf count: Int, pace: TimeInterval = 0) {
            (self.count, type) = (count, "application/octet-stream")
            read = { range in
                if pace > 0 { Thread.sleep(forTimeInterval: pace) }
                var piece = Data(capacity: range.count)
                while piece.count < range.count {
                    let start = (range.lowerBound + piece.count) % Self.pattern.count
                    piece += Self.pattern[start..<min(Self.pattern.count, start + range.count - piece.count)]
                }
                return piece
            }
        }
        /// A prime length, so no two pieces a power of two apart are alike.
        private static let pattern: Data = {
            var state: UInt32 = 1
            return Data(
                (0..<1_048_573).map { _ in
                    state = state &* 1_664_525 &+ 1_013_904_223
                    return UInt8(state >> 24)
                })
        }()
    }

    public enum Answer: Sendable {
        case file(File)
        case status(String, headers: [String: String] = [:], body: String = "")
    }

    private var listening: NWParameters
    private var shown: Identity
    private let isProxied: Bool
    private let isSecure: Bool
    private let answer: @Sendable (Request) -> Answer
    private let queue = DispatchQueue(label: "secure-stub")
    private var listener: NWListener?
    private var port = NWEndpoint.Port.any
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var seen: [Request] = []
    private var written = 0

    public var url: URL { queue.sync { address } }
    private var address: URL { URL(string: "http\(isSecure ? "s" : "")://127.0.0.1:\(port.rawValue)")! }
    public var requests: [Request] { queue.sync { seen } }
    /// Bytes of bodies handed to the network so far.
    public var sent: Int { queue.sync { written } }
    public var connected: Int { queue.sync { connections.count } }

    /// What the login proxy gives whoever it lets in, to come back with instead of the header.
    public static let cookie = "CF_Authorization"

    /// `needs`: a login proxy stands in front. Without this header, or with another value, it sends every request to its
    /// login page on another host, and with it every answer gets a cookie, as Cloudflare Access does.
    /// `secure`: false for plain http, as most servers at home speak.
    public init(
        _ identity: Identity = .one, needs header: ServerHeader? = nil, secure: Bool = true,
        answer: @escaping @Sendable (Request) -> Answer = { _ in .status("200 OK", body: "{}") }
    ) async throws {
        (listening, shown) = (secure ? Self.showing(identity) : .tcp, identity)
        (isProxied, isSecure) = (header != nil, secure)
        self.answer = { request in
            guard let header, request.value(header.name) != header.value else { return answer(request) }
            return .status("302 Found", headers: ["Location": "https://login.example/"])
        }
        try await start()
    }

    private static func showing(_ identity: Identity) -> NWParameters {
        let (key, certificate) = made[identity]!
        let attributes =
            [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClass: kSecAttrKeyClassPrivate]
            as CFDictionary
        let secret = SecKeyCreateWithData(Data(base64Encoded: key)! as CFData, attributes, nil)!
        let shown = SecCertificateCreateWithData(nil, Data(base64Encoded: certificate)! as CFData)!
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(
            tls.securityProtocolOptions, sec_identity_create(SecIdentityCreate(nil, shown, secret)!)!)
        let parameters = NWParameters(tls: tls)
        parameters.allowLocalEndpointReuse = true
        return parameters
    }

    /// One Kinofin already knows, as after signing in: its certificate is trusted, and its header goes along.
    public static func guarded(
        _ identity: Identity = .one, needs header: ServerHeader? = nil,
        answer: @escaping @Sendable (Request) -> Answer = { _ in .status("200 OK", body: "{}") }
    ) async throws -> SecureStubServer {
        let server = try await SecureStubServer(identity, needs: header, answer: answer)
        ServerAccess.trust(identity.fingerprint, at: server.url)
        ServerAccess.setHeaders(header.map { [$0] } ?? [], at: server.url)
        return server
    }

    /// Without its queue: nobody else has it any more, and the last to let go may be an answer that runs on it.
    deinit {
        // The next test's server may get this port.
        ServerAccess.trust(nil, at: address)
        ServerAccess.setHeaders([], at: address)
        end()
    }

    /// Whether nobody asks it for one of these while the test asks it ten things of its own, one after another and each
    /// after `wait`. What tries again by itself after as long has its turns in between, however late a busy Mac makes all
    /// of them.
    public func isLeftAlone(
        for wait: Duration = .zero, _ counts: @Sendable (Request) -> Bool = { _ in true }
    ) async throws -> Bool {
        // Who is there is the one question that still leaves the app where the headers are refused.
        let ours = "/left-alone/System/Info/Public"
        func asked() -> Int { requests.count { $0.path != ours && counts($0) } }
        let (before, transport) = (asked(), URLSessionTransport())
        for _ in 0..<10 {
            try await Task.sleep(for: wait)
            _ = try? await transport.send(URLRequest(url: url.appending(path: ours)))
        }
        return asked() == before
    }

    /// Listens, on the port it had before if it has been stopped, and with another certificate if one is given.
    public func start(_ identity: Identity? = nil) async throws {
        if let identity { (listening, shown) = (Self.showing(identity), identity) }
        listening.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
        // The listener before it may not have let go of the port yet.
        for _ in 0..<500 {
            let listener = try NWListener(using: listening)
            let (states, report) = AsyncStream<Bool>.makeStream()
            listener.stateUpdateHandler = {
                switch $0 {
                case .ready: report.yield(true)
                case .waiting, .failed: report.yield(false)
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self, shown] in self?.accept($0, showing: shown) }
            listener.start(queue: queue)
            if await states.first(where: { _ in true }) == true {
                return queue.sync { (self.listener, port) = (listener, listener.port!) }
            }
            listener.cancel()
            try await Task.sleep(for: .milliseconds(10))
        }
        throw POSIXError(.EADDRINUSE)
    }

    /// Gone: nothing listens, and every connection breaks off where it is.
    public func stop() { queue.sync { end() } }

    private func end() {
        listener?.cancel()
        listener = nil
        // Not `forceCancel`: a reset among data still on its way now and then gets lost, and a test waits for a minute.
        for connection in connections.values { connection.cancel() }
        connections = [:]
    }

    private func accept(_ connection: NWConnection, showing certificate: Identity) {
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            switch state {
            case .failed: connection?.cancel()
            case .cancelled: self?.connections[id] = nil
            default: break
            }
        }
        connection.start(queue: queue)
        serve(connection, Data(), showing: certificate)
    }

    /// One request after another on the same connection. One given up on at the certificate ends here too, with nothing.
    private func serve(_ connection: NWConnection, _ waiting: Data, showing certificate: Identity) {
        if let end = waiting.range(of: Data("\r\n\r\n".utf8)) {
            let lines = String(decoding: waiting[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let words = lines[0].split(separator: " ").map(String.init)
            var request = Request(
                method: words[0], path: words[1], lines: Array(lines.dropFirst()), certificate: certificate)
            // Past its body, once that is here.
            let next = end.upperBound + (request.value("Content-Length").flatMap { Int($0) } ?? 0)
            if waiting.endIndex >= next {
                request.body = Data(waiting[end.upperBound..<next])
                seen.append(request)
                return reply(to: request, on: connection, then: Data(waiting[next...]))
            }
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self, let data, !done, error == nil else { return connection.cancel() }
            serve(connection, waiting + data, showing: certificate)
        }
    }

    private func reply(to request: Request, on connection: NWConnection, then rest: Data) {
        var status: String
        var headers: [String: String]
        var file: File
        var range: Range<Int>
        switch answer(request) {
        case .status(let line, let extra, let body):
            (status, headers, file) = (line, extra, File(Data(body.utf8)))
            range = 0..<file.count
        case .file(let whole):
            // Without a date, a download that broke off can't go on from where it was.
            let modified = "Wed, 02 Dec 2026 10:00:00 GMT"
            (status, file) = ("200 OK", whole)
            headers = ["Accept-Ranges": "bytes", "Content-Type": whole.type, "Last-Modified": modified]
            range = 0..<file.count
            if let asked = request.value("Range") {
                let ends = asked.dropFirst("bytes=".count).split(separator: "-", omittingEmptySubsequences: false).map {
                    Int($0)
                }
                let first = ends[0] ?? max(0, file.count - (ends[1] ?? 0))
                range = first..<min(file.count, ends[0] == nil ? file.count : ends[1].map { $0 + 1 } ?? file.count)
                status = "206 Partial Content"
                headers["Content-Range"] = "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(file.count)"
            }
        }
        headers["Content-Length"] = "\(range.count)"
        if isProxied {
            headers["Set-Cookie"] =
                "\(Self.cookie)=let-me-in; Path=/; Secure; HttpOnly; Expires=Fri, 31 Dec 2100 00:00:00 GMT"
        }
        let head = ["HTTP/1.1 \(status)"] + headers.map { "\($0.key): \($0.value)" }
        connection.send(content: Data((head.joined(separator: "\r\n") + "\r\n\r\n").utf8), completion: .idempotent)
        send(file, request.method == "HEAD" ? range.lowerBound..<range.lowerBound : range, on: connection) {
            [weak self] in
            if file.isLast {
                // Over TLS a `cancel` drops what hasn't left yet (1 answer in 8, measured), so it comes a moment later.
                // A tenth of a second was too short under the thread checker.
                self?.queue.asyncAfter(deadline: .now() + 0.5) { connection.cancel() }
            } else {
                self?.serve(connection, rest, showing: request.certificate)
            }
        }
    }

    /// The next piece once this one is on its way: a reader that stops stops this too.
    private func send(_ file: File, _ range: Range<Int>, on connection: NWConnection, done: @escaping () -> Void) {
        guard !range.isEmpty else { return done() }
        let piece = range.lowerBound..<min(range.upperBound, range.lowerBound + 262_144)
        nonisolated(unsafe) let done = done
        connection.send(
            content: file.read(piece),
            completion: .contentProcessed { [weak self] error in
                guard let self, error == nil else { return connection.cancel() }
                written += piece.count
                send(file, piece.upperBound..<range.upperBound, on: connection, done: done)
            })
    }

    /// Throwaway keys (X9.63) and their certificates: no secret, and nothing trusts them.
    private static let made: [Identity: (key: String, certificate: String)] = [
        .one: (
            "BJP0tzQWLVb8SH0xL4uheVIE4WyDsOAGYe1Kjpan4hMRaLYofblBDtZu06u6ZGhsGUMrrAOxN/NJgs9AEddq9JHZa1liy0G5"
                + "7quQ1wxZvOMGSr0P710ZT9rOBp7jLupvsQ==",
            "MIIBYTCCAQigAwIBAgIUchcc9TkNwwpcsoHwN4+h+yYv9rEwCgYIKoZIzj0EAwIwFjEUMBIGA1UEAwwLb25lLmV4YW1wbGUw"
                + "IBcNMjYxMjIyMDQ1NTAwWhgPMjEyNjExMjgwNDU1MDBaMBYxFDASBgNVBAMMC29uZS5leGFtcGxlMFkwEwYHKoZIzj0CAQYI"
                + "KoZIzj0DAQcDQgAEk/S3NBYtVvxIfTEvi6F5UgThbIOw4AZh7UqOlqfiExFotih9uUEO1m7Tq7pkaGwZQyusA7E380mCz0AR"
                + "12r0kaMyMDAwHQYDVR0OBBYEFE2nCSHVr6Fu0qjcFeAS6erdBwPlMA8GA1UdEwEB/wQFMAMBAf8wCgYIKoZIzj0EAwIDRwAw"
                + "RAIgV1q3WLbJecEBL54lAhpYVIIjcdx13u9MKNP4l2WSSucCIEDg8ZddW7qb1iqwxI4RQJyyTvlmiaZtYc19j6rdjoM3"
        ),
        .two: (
            "BIgrAwypadlztSc1TgcxY3v2InX/IpNk/C6apcKkpU3Kd00lQJfL3FTjM6UnqYxG+wGFEU0YUWGNwdgG1Uqbxz4qeBxkTvjP"
                + "uUCEpd1IhhgqcqkVNG+uFjaz+vBKhwOVcw==",
            "MIIBYzCCAQigAwIBAgIUTFNbrupJNGo2jZCAQhHmE4By5BYwCgYIKoZIzj0EAwIwFjEUMBIGA1UEAwwLdHdvLmV4YW1wbGUw"
                + "IBcNMjYxMjIyMDQ1NTAwWhgPMjEyNjExMjgwNDU1MDBaMBYxFDASBgNVBAMMC3R3by5leGFtcGxlMFkwEwYHKoZIzj0CAQYI"
                + "KoZIzj0DAQcDQgAEiCsDDKlp2XO1JzVOBzFje/Yidf8ik2T8LpqlwqSlTcp3TSVAl8vcVOMzpSepjEb7AYURTRhRYY3B2AbV"
                + "SpvHPqMyMDAwHQYDVR0OBBYEFHODXJ5V7+i1ZfRvQO99XXbEit8YMA8GA1UdEwEB/wQFMAMBAf8wCgYIKoZIzj0EAwIDSQAw"
                + "RgIhAIF+S5sByQCnEE4efdK6KQbWjIkbiPz5blIsYKRtGBsMAiEA+AcQPJINb/Sf6PWNJ44Em7k1Nrof8WU0fUMknrR6Y0A="
        ),
    ]
}
