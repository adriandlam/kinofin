import CryptoKit
import Foundation
import Security
import Synchronization

/// A name and value every request to one server carries, for the login proxy in front of it. The value is a secret:
/// printed, logged or dumped, a header is only its name.
public struct ServerHeader: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    public var name: String
    public var value: String

    public init(name: String, value: String) { (self.name, self.value) = (name, value) }

    public var description: String { name }
    public var debugDescription: String { name }
    public var customMirror: Mirror { Mirror(self, children: ["name": name]) }

    public enum Problem: Sendable { case authorization, unusable }

    /// Why it can't be sent; nil when it can. Jellyfin's own sign-in is in `Authorization`, and the rest here belongs to
    /// the connection. A name is a token and a value printable ASCII (RFC 9110, 5.5 and 5.6.2): a line break in either
    /// would start another header.
    public var problem: Problem? {
        let key = name.lowercased()
        if key == "authorization" { return .authorization }
        let taken: Set = [
            "host", "connection", "content-length", "content-type", "transfer-encoding", "range", "if-range", "upgrade",
            "te", "expect",
        ]
        guard !taken.contains(key), !key.hasPrefix("sec-websocket-"),
            name.wholeMatch(of: /[A-Za-z0-9!#$%&'*+.^_`|~\-]+/) != nil,
            value.wholeMatch(of: /[\x21-\x7E](?:[\x20-\x7E\t]*[\x21-\x7E])?/) != nil
        else { return .unusable }
        return nil
    }
}

/// The certificate a server shows: who it says it is, until when, and its fingerprint, which is what gets trusted. A
/// renewed one has another, so it is asked about again.
public struct ServerCertificate: Equatable, Sendable {
    public let name: String
    public let expires: Date?
    public var hasRunOut: Bool { expires.map { $0 < .now } ?? false }
    /// SHA-256 of the whole certificate, in hex.
    public let fingerprint: String

    public init(name: String, expires: Date?, fingerprint: String) {
        // Whoever made the certificate wrote its name, and a question shows it: one short line, whatever they wrote.
        self.name = String(name.filter { !$0.isNewline }.prefix(64))
        (self.expires, self.fingerprint) = (expires, fingerprint)
    }

    init?(_ trust: SecTrust) {
        guard let own = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else { return nil }
        let digest = SHA256.hash(data: SecCertificateCopyData(own) as Data)
        self.init(
            name: SecCertificateCopySubjectSummary(own) as String? ?? "",
            expires: SecCertificateCopyNotValidAfterDate(own) as Date?,
            fingerprint: digest.map { String(format: "%02x", $0) }.joined())
    }
}

/// Why a server that is there can't be used, when only the person can say what to do about it.
public enum ServerTrouble: Equatable, Sendable {
    case certificate(ServerCertificate)
    /// Something else answers in Jellyfin's place: a login page that wants a header, or another one.
    case loginPage
}

/// What each server needs beyond Jellyfin's sign-in: headers for the login proxy in front of it, and the certificate the
/// person trusted there. Read where the bytes leave, so nothing that asks a server has to remember it. By origin: what
/// is sent to or trusted at one address says nothing about another. Only https: over plain http anybody on the way
/// could read the header, and there is no certificate.
public enum ServerAccess {
    private struct Needs: Equatable {
        var headers: [ServerHeader] = []
        var trusted: String?
        /// Trusted, but nobody there has said yet that they are the server (`tryOut`).
        var trial: String?
        var trouble: ServerTrouble?

        var passing: String? { trial ?? trusted }
        var refusesHeaders: Bool { !headers.isEmpty && trouble == .loginPage }
    }
    private static let known = Mutex<[String: Needs]>([:])

    private static func origin(_ url: URL?) -> String? {
        url.flatMap(RedirectPolicy.origin).flatMap { $0.hasPrefix("https:") ? $0 : nil }
    }

    private static func needs(at url: URL?) -> Needs? {
        // Empty for nearly everybody: then a request costs no more than this look.
        known.withLock { known in known.isEmpty ? nil : origin(url).flatMap { known[$0] } }
    }

    private static func change(_ url: URL?, _ edit: (inout Needs) -> Void) {
        if let origin = origin(url) { change(at: origin, edit) }
    }

    private static func change(at origin: String, _ edit: (inout Needs) -> Void) {
        known.withLock { known in
            var needs = known[origin] ?? Needs()
            edit(&needs)
            known[origin] = needs == Needs() ? nil : needs
        }
    }

    public static func headers(at url: URL) -> [ServerHeader] { needs(at: url)?.headers ?? [] }
    public static func setHeaders(_ headers: [ServerHeader], at url: URL) {
        // Of two with one name the last counts, whoever sends them.
        let kept = headers.reduce(into: [ServerHeader]()) { kept, header in
            kept.removeAll { $0.name.lowercased() == header.name.lowercased() }
            kept.append(header)
        }
        change(url) {
            // What was noted about the old headers says nothing about new ones.
            if $0.headers != kept, $0.trouble == .loginPage { $0.trouble = nil }
            $0.headers = kept
        }
    }
    /// The fingerprint trusted at this address; nil leaves it to the system.
    public static func trusted(at url: URL) -> String? { needs(at: url)?.trusted }
    public static func trust(_ fingerprint: String?, at url: URL) {
        change(url) { ($0.trusted, $0.trial) = (fingerprint, nil) }
    }

    /// Trusted by the person, but nobody there has said yet that they are the server: it passes, and only for what
    /// carries no sign-in, as the app may have one for that very address. `trust` keeps it, nil takes it back, and so
    /// does the server when it shows the one trusted before (`endTrial`).
    public static func tryOut(_ fingerprint: String?, at url: URL) { change(url) { $0.trial = fingerprint } }
    /// The one that is only tried out there.
    package static func onTrial(at url: URL) -> String? { needs(at: url)?.trial }
    /// What was tried out isn't the server's, which shows the one trusted before: a hotel's Wi-Fi has let the person
    /// through by now. False when nothing was tried out there, or this is another one.
    static func endTrial(_ shown: ServerCertificate, at url: URL?) -> Bool {
        guard let needs = needs(at: url), needs.trial != nil, needs.trusted == shown.fingerprint else { return false }
        change(url) { $0.trial = nil }
        return true
    }
    /// Jellyfin's, in a header or in the address (`JellyfinClient.playlist`), or Seerr's, which may be at the same one.
    private static func hasSignIn(_ request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"") == true
            || request.url?.query()?.contains(/api_?key=/.ignoresCase()) == true
            || ["X-Api-Key", "Cookie"].contains { request.value(forHTTPHeaderField: $0) != nil }
    }
    /// What doesn't leave the app: the sign-in where a certificate is only tried out, and all but the question of who
    /// is there where the headers were refused (`refusesHeaders`).
    static func holdsBack(_ request: URLRequest) -> Bool {
        guard let url = request.url, let needs = needs(at: url) else { return false }
        return needs.trial != nil && hasSignIn(request)
            || needs.refusesHeaders && !url.path.hasSuffix("/System/Info/Public")
    }
    /// The fingerprint of the certificate that passes there now.
    static func passing(at url: URL) -> String? { needs(at: url)?.passing }

    /// Whether a player, and the phone's background downloads, need another way there: neither can be given a
    /// certificate, or a header that stays on its server after a redirect.
    public static func isGuarded(_ url: URL) -> Bool {
        needs(at: url).map { !$0.headers.isEmpty || $0.trusted != nil } ?? false
    }

    /// The request with its server's headers. Called where the bytes leave and nowhere else, so nothing keeps one.
    package static func prepared(_ request: URLRequest) -> URLRequest {
        guard let headers = needs(at: request.url)?.headers, !headers.isEmpty else { return request }
        var request = request
        for header in headers { request.setValue(header.value, forHTTPHeaderField: header.name) }
        return request
    }

    /// Answers a task's question about the certificate at its address. nil where nobody trusted one: there no one is
    /// asked, and the system decides alone. For what carries the sign-in, one that is only tried out isn't trusted.
    static func trustDelegate(for request: URLRequest) -> TrustedCertificate? {
        needs(at: request.url).flatMap { hasSignIn(request) ? $0.trusted : $0.passing }.map(TrustedCertificate.init)
    }

    /// The certificate the person trusted there passes, by its fingerprint; about any other the system decides.
    fileprivate static func answer(
        _ challenge: URLAuthenticationChallenge, taking fingerprint: String?
    ) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard let fingerprint, let trust = challenge.protectionSpace.serverTrust
        else { return (.performDefaultHandling, nil) }
        if ServerCertificate(trust)?.fingerprint == fingerprint { return (.useCredential, URLCredential(trust: trust)) }
        // The server has one by now that everybody trusts: it needs nothing more, and AirPlay can have its pictures again.
        // `AccountStore.dropCertificate` notes it in the file.
        if SecTrustEvaluateWithError(trust, nil) {
            change(at: RedirectPolicy.origin(challenge.protectionSpace)) { ($0.trusted, $0.trial) = (nil, nil) }
        }
        return (.performDefaultHandling, nil)
    }

    /// For a download, which has the sign-in: one that is only tried out doesn't pass. A download iOS runs by itself
    /// follows a redirect unasked and takes custom headers along, but asks before it trusts any https host. Any but its
    /// own is turned away there, before anything is sent.
    package static func answer(
        _ challenge: URLAuthenticationChallenge, onlyTo url: URL?
    ) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard let url, RedirectPolicy.origin(url) == RedirectPolicy.origin(challenge.protectionSpace)
        // Not cancelled: that error (-999) reads as Kinofin's own pause.
        else { return (.rejectProtectionSpace, nil) }
        return answer(challenge, taking: trusted(at: url))
    }

    // MARK: What stood in the way

    /// What stood between Kinofin and Jellyfin when it was last asked who it is.
    public static func trouble(at url: URL) -> ServerTrouble? { needs(at: url)?.trouble }

    /// Its login proxy didn't take the headers it was sent. Only the person can change that, and some proxies lock out
    /// whoever keeps trying, so nothing asks again by itself.
    package static func refusesHeaders(at url: URL) -> Bool { needs(at: url)?.refusesHeaders == true }

    static func note(_ trouble: ServerTrouble?, at url: URL?) {
        if trouble != nil || needs(at: url)?.trouble != nil { change(url) { $0.trouble = trouble } }
    }

    /// Jellyfin answers `/System/Info/Public` for anybody: it never sends that question on to sign in, nor refuses it
    /// (a network it doesn't let in gets a 503). A 404 is no login page either: a proxy says that of a server that is
    /// off. Nor is a site that has moved for good: a mistyped address often ends at one, and no proxy may say that of a
    /// sign-in, as it would be remembered.
    static func isLoginPage(_ answer: HTTPURLResponse) -> Bool {
        switch answer.statusCode {
        case 301, 308: false
        case 300..<400, 401, 403, 407: true
        case 200..<300: answer.mimeType?.lowercased() == "text/html"
        default: false
        }
    }
}

extension HTTPTransport {
    /// Jellyfin's first question, `/System/Info/Public`. What stood in the way is noted for whoever can ask the person.
    package func askWho(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let answer = try await send(request)
            ServerAccess.note(ServerAccess.isLoginPage(answer.1) ? .loginPage : nil, at: request.url)
            return answer
        } catch JellyfinError.untrustedCertificate {
            // `URLSessionTransport` has noted which.
            throw JellyfinError.untrustedCertificate
        } catch {
            // Called off as another address answered first: this one has said nothing.
            if !Task.isCancelled { ServerAccess.note(nil, at: request.url) }
            throw error
        }
    }
}

/// Given to a task only where a certificate was trusted (`ServerAccess.trustDelegate`), so an ordinary server's tasks ask
/// nobody. It answers that one question: about a redirect the session's own delegate is still the one asked. It takes the
/// one trusted when the task was made and no other: another may be tried out before the server shows its own, and the
/// session would go on taking it.
final class TrustedCertificate: NSObject, URLSessionTaskDelegate {
    let fingerprint: String

    init(_ fingerprint: String) { self.fingerprint = fingerprint }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let (answer, credential) = ServerAccess.answer(challenge, taking: fingerprint)
        completionHandler(answer, credential)
    }
}
