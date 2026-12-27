import Foundation
import KinofinKit
import Observation

public enum ApproveOutcome: Equatable, Sendable {
    case pending, accepted, rejected, unreachable, signedOut

    public static func failure(_ error: any Error) -> Self {
        switch error {
        case JellyfinError.unreachable, JellyfinError.untrustedCertificate: .unreachable
        case JellyfinError.unauthorized: .signedOut
        // Said nothing about the code: the same one can be sent again. A 500 did: Jellyfin's answer to a code already used.
        case JellyfinError.server(let status) where status != 500 && HTTPStatus.isTemporary(status): .unreachable
        default: .rejected
        }
    }

    public func line(server: String) -> String? {
        switch self {
        case .rejected: "\(server) didn’t accept the code."
        case .unreachable: "Can’t reach \(server)."
        case .signedOut: "Sign in to \(server) again in Settings."
        case .pending, .accepted: nil
        }
    }
}

public struct ApprovePresentation: Equatable, Sendable {
    public enum Phase: Equatable, Sendable { case ready, working, failed, done }
    public struct Row: Equatable, Identifiable, Sendable {
        public let id: String
        public let name: String
        public let code: String
        public var outcome: ApproveOutcome
        public var line: String { "\(name), \(FirstRunPresentation.groupedCode(code))" }

        public init(id: String, name: String, code: String, outcome: ApproveOutcome = .pending) {
            self.id = id; self.name = name; self.code = code; self.outcome = outcome
        }
    }

    public let name: String
    public let kind: ApproveLink.Kind?
    /// Who is signed in on each server it asks, once each: a different account on a second server is shown too.
    public let people: [FirstRunPerson]
    public var person: FirstRunPerson { people.first ?? FirstRunPerson(id: "", name: "") }
    public var rows: [Row]
    public var phase: Phase
    public var unknownServer: Bool { rows.isEmpty }
    public var busy: Bool { phase == .working || phase == .done }
    public var button: String { phase == .failed ? "Try Again" : "Approve" }
    /// Every server left has turned the code or this sign-in down. Asked again it would say the same, so only a new scan
    /// helps.
    public var refused: Bool {
        phase == .failed && !rows.contains { $0.outcome == .pending || $0.outcome == .unreachable }
    }
    /// The sheet has nothing to press: it only says why.
    public var ended: Bool { unknownServer || refused }
    /// The outcome from each server, with the successful sign-ins first.
    public var failureLine: String? {
        let lines = rows.compactMap { $0.outcome.line(server: $0.name) }
        guard !lines.isEmpty else { return nil }
        let done = rows.filter { $0.outcome == .accepted }.map(\.name)
        let signedIn = done.isEmpty ? [] : ["Signed in on \(FirstRunPresentation.serverNames(done))."]
        return (signedIn + lines + (refused ? ["Scan the code again."] : [])).joined(separator: " ")
    }
    /// Some servers went through and some didn't.
    public var partial: Bool { phase == .failed && rows.contains { $0.outcome == .accepted } }
    public var approvalAccessibilityValue: String {
        switch phase {
        case .working: "Approving"
        case .done: "Approved"
        case .ready, .failed: ""
        }
    }
    public var question: String {
        guard !rows.isEmpty else { return "\(name) is signing in to a server you’re not signed in to." }
        // For the moment before the sheet closes: what happened, not the question again.
        if phase == .done { return "\(name) is signed in." }
        // After a partial failure, only what Try Again will still ask.
        let left = rows.filter { $0.outcome != .accepted }
        let names = (phase == .failed && !left.isEmpty ? left : rows).map(\.name)
        // The person is the row under it, with their face: the question is only which device and where.
        return "Sign in \(name) to \(FirstRunPresentation.serverNames(names))?"
    }
    /// The way on from a code for a server this device isn't signed in to.
    public var unknownServerHint: String? {
        unknownServer ? "To approve it, sign in to that server in Settings, then scan the code again." : nil
    }
    public var glyph: String {
        if phase == .done { return "checkmark.circle.fill" }
        return switch kind {
        case .tv: DestinationPresentation.glyph(for: .tv)
        case .tablet: DestinationPresentation.glyph(for: .iPad)
        case .phone: "iphone"
        case .computer: DestinationPresentation.glyph(for: .mac)
        case nil: DestinationPresentation.glyph(for: .other)
        }
    }

    public init(name: String, kind: ApproveLink.Kind?, people: [FirstRunPerson], rows: [Row], phase: Phase = .ready) {
        self.name = name; self.kind = kind; self.people = people; self.rows = rows; self.phase = phase
    }
    public init(name: String, kind: ApproveLink.Kind?, person: FirstRunPerson, rows: [Row], phase: Phase = .ready) {
        self.init(name: name, kind: kind, people: [person], rows: rows, phase: phase)
    }
}

@MainActor @Observable public final class ApproveModel: Identifiable {
    public let id = UUID()
    public private(set) var presentation: ApprovePresentation
    public private(set) var completedAt: Date?
    @ObservationIgnored private let servers: [SignedInServer]
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void

    public init(link: ApproveLink, servers: [SignedInServer], people: [String: FirstRunPerson],
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.servers = servers
        self.now = now
        self.sleep = sleep
        let rows = link.codes.compactMap { code -> ApprovePresentation.Row? in
            guard let server = servers.first(where: { $0.id == code.serverID }) else { return nil }
            return .init(id: server.id, name: server.name, code: code.value)
        }
        var named = Set<String>()
        let found = rows.compactMap { people[$0.id] }.filter { named.insert($0.name).inserted }
        presentation = ApprovePresentation(name: link.name, kind: link.kind, people: found, rows: rows)
    }

    public func approve() async {
        guard !presentation.unknownServer, !presentation.busy else { return }
        presentation.phase = .working
        let pending = presentation.rows.filter { $0.outcome != .accepted }
        let servers = servers
        await withTaskGroup(of: (String, ApproveOutcome).self) { group in
            for row in pending {
                guard let client = servers.first(where: { $0.id == row.id })?.client else { continue }
                group.addTask {
                    // The answer first, then the pair: in one, the released app loses it (`ReleaseBuildTests`).
                    let outcome: ApproveOutcome
                    do {
                        outcome = try await client.quickConnectAuthorize(code: row.code) ? .accepted : .rejected
                    } catch {
                        outcome = .failure(error)
                    }
                    return (row.id, outcome)
                }
            }
            for await (id, result) in group {
                if let index = presentation.rows.firstIndex(where: { $0.id == id }) { presentation.rows[index].outcome = result }
            }
        }
        presentation.phase = presentation.rows.allSatisfy { $0.outcome == .accepted } ? .done : .failed
        if presentation.phase == .done { completedAt = now() }
    }

    /// Long enough to read the name of the device and that it's signed in.
    private static let shown = 2.0

    public func shouldClose(at date: Date) -> Bool {
        completedAt.map { date >= $0.addingTimeInterval(Self.shown) } ?? false
    }

    public func waitToClose() async -> Bool {
        guard let completedAt else { return false }
        do { try await sleep(.seconds(max(0, completedAt.addingTimeInterval(Self.shown).timeIntervalSince(now())))) }
        catch { return false }
        return !Task.isCancelled && shouldClose(at: now())
    }
}

@MainActor @Observable public final class ApproveInbox {
    public private(set) var sheet: ApproveModel?
    public init() {}

    public func open(_ url: URL, servers: [SignedInServer], people: [String: FirstRunPerson]) {
        guard sheet == nil, !servers.isEmpty, Self.wellFormed(url),
            let link = ApproveLink(url: url, signedInServerIDs: Set(servers.map(\.id))) else { return }
        sheet = ApproveModel(link: link, servers: servers, people: people)
    }

    public func close() { sheet = nil }

    /// An approve link with at least one code a server could take, on any server: one with none is malformed and shows
    /// nothing. (Codes for servers this phone isn't signed in to still say so.)
    public static func wellFormed(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return (parts.queryItems ?? []).contains { item in
            guard item.name == "code", let value = item.value, let colon = value.lastIndex(of: ":") else { return false }
            return ApproveLink.Code(serverID: String(value[..<colon]), value: String(value[value.index(after: colon)...])) != nil
        }
    }
}
