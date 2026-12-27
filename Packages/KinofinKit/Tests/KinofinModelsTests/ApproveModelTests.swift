import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

private final class ApprovalClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_800_000_000)
    func now() -> Date { lock.withLock { date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { date.addTimeInterval(seconds) } }
}

private final class ApprovalAnswers: @unchecked Sendable {
    private let lock = NSLock()
    private var failing = true
    func acceptAll() { lock.withLock { failing = false } }
    func handle(_ request: URLRequest) throws -> (Int, Data) {
        if request.url?.host() == "two.example.com", lock.withLock({ failing }) { throw JellyfinError.unreachable }
        return (200, Data("true".utf8))
    }
}

private func approvalServers(_ transport: any HTTPTransport) -> [SignedInServer] {
    ["one", "two"].map { id in SignedInServer(id: id, name: id == "one" ? "Bristol" : "Edinburgh", client: JellyfinClient(
        baseURL: URL(string: "https://\(id).example.com")!, identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"),
        token: "\(id)-token", userID: "\(id)-user", transport: transport)) }
}

private func approvalLink() throws -> ApproveLink {
    try #require(ApproveLink(url: URL(string: "kinofin://approve?name=Living%20Room&kind=tv&code=one:123456&code=two:654321")!, signedInServerIDs: ["one", "two"]))
}

@MainActor @Suite struct ApproveModelTests {
    @Test func openingDoesNotApproveAndTheSecondLinkIsIgnoredUntilTheSheetCloses() throws {
        let transport = FakeTransport { _ in (200, Data("true".utf8)) }
        let inbox = ApproveInbox()
        let link = try approvalLink()
        inbox.open(link.url, servers: [], people: [:])
        #expect(inbox.sheet == nil)
        inbox.open(link.url, servers: approvalServers(transport), people: ["one": FirstRunPerson(id: "u", name: "Alex")])
        let id = try #require(inbox.sheet?.id)
        #expect(inbox.sheet?.presentation.person.name == "Alex" && transport.requests.isEmpty)
        inbox.open(ApproveLink(name: "Other", kind: .computer, codes: []).url, servers: approvalServers(transport), people: [:])
        #expect(inbox.sheet?.id == id)
        inbox.close()
        #expect(transport.requests.isEmpty)
        // A link without a single code is malformed: nothing shows.
        inbox.open(ApproveLink(name: nil, kind: nil, codes: []).url, servers: approvalServers(transport), people: [:])
        #expect(inbox.sheet == nil)
    }

    @Test func partialSuccessRetriesOnlyTheFailureAndUsesEachServersOwnCredentials() async throws {
        let answers = ApprovalAnswers()
        let transport = FakeTransport(answers.handle)
        let clock = ApprovalClock()
        let model = ApproveModel(link: try approvalLink(), servers: approvalServers(transport),
            people: ["one": FirstRunPerson(id: "1", name: "Alex"), "two": FirstRunPerson(id: "2", name: "Different")], now: clock.now, sleep: { _ in })
        await model.approve()
        #expect(model.presentation.phase == .failed)
        #expect(model.presentation.rows.map(\.outcome) == [.accepted, .unreachable])
        #expect(model.presentation.button == "Try Again" && !model.presentation.ended)
        #expect(model.presentation.people.map(\.name) == ["Alex", "Different"])
        answers.acceptAll()
        await model.approve()
        #expect(model.presentation.phase == .done && transport.requests.count == 3)
        #expect(model.presentation.approvalAccessibilityValue == "Approved")
        #expect(transport.requests.filter { $0.url?.host() == "one.example.com" }.count == 1)
        for request in transport.requests {
            let id = request.url?.host() == "one.example.com" ? "one" : "two"
            #expect(request.httpMethod == "POST" && request.url?.path == "/QuickConnect/Authorize")
            #expect(request.value(forHTTPHeaderField: "Authorization")?.contains("\(id)-token") == true)
            #expect(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems == [URLQueryItem(name: "code", value: id == "one" ? "123456" : "654321")])
        }
        #expect(!model.shouldClose(at: clock.now()))
        clock.advance(1.999)
        #expect(!model.shouldClose(at: clock.now()))
        clock.advance(0.001)
        #expect(model.shouldClose(at: clock.now()))
        #expect(await model.waitToClose())
        await model.approve()
        #expect(transport.requests.count == 3)
    }

    @Test func falseAndRejectedCodesStayOnTheSheetWithTheServerNamed() async throws {
        let transport = FakeTransport { _ in (200, Data("false".utf8)) }
        let model = ApproveModel(link: try approvalLink(), servers: approvalServers(transport), people: [:])
        await model.approve()
        #expect(model.presentation.rows.allSatisfy { $0.outcome == .rejected })
        #expect(model.presentation.rows[0].outcome.line(server: "Bristol") == "Bristol didn’t accept the code.")
        #expect(ApproveOutcome.failure(JellyfinError.unreachable).line(server: "Edinburgh") == "Can’t reach Edinburgh.")
        // The same code would be turned down again: the sheet says what helps, and has no Try Again.
        #expect(model.presentation.refused && model.presentation.ended)
        #expect(model.presentation.failureLine
            == "Bristol didn’t accept the code. Edinburgh didn’t accept the code. Scan the code again.")
        #expect(ApproveOutcome.failure(JellyfinError.server(status: 400)) == .rejected)
        // A server having a bad moment said nothing about the code.
        #expect(ApproveOutcome.failure(JellyfinError.server(status: 503)) == .unreachable)
        // Jellyfin 10.11 and 12.4 answer 500 to a code somebody already used: no use sending it again.
        #expect(ApproveOutcome.failure(JellyfinError.server(status: 500)) == .rejected)
        #expect(ApproveOutcome.failure(JellyfinError.untrustedCertificate) == .unreachable)
        #expect(model.completedAt == nil)
    }

    @Test func aServerThatEndedTheSignInAsksForItFirst() async throws {
        let transport = FakeTransport { _ in (401, Data()) }
        let model = ApproveModel(link: try approvalLink(), servers: approvalServers(transport), people: [:])
        await model.approve()
        #expect(model.presentation.ended && model.presentation.failureLine
            == "Sign in to Bristol again in Settings. Sign in to Edinburgh again in Settings. Scan the code again.")
    }

    @Test func questionsAndCodeLinesNameOneTwoAndThreeServers() {
        let person = FirstRunPerson(id: "u", name: "Alex")
        let rows = ["Bristol", "Edinburgh", "Leeds"].map { ApprovePresentation.Row(id: $0, name: $0, code: "123456") }
        let expected = ["Bristol", "Bristol and Edinburgh", "Bristol, Edinburgh and Leeds"]
        for count in 1...3 {
            let values = ApprovePresentation(name: "Living Room", kind: .tv, person: person, rows: Array(rows.prefix(count)))
            #expect(values.question == "Sign in Living Room to \(expected[count - 1])?")
            #expect(values.rows[0].line == "Bristol, 123 456")
        }
        let empty = ApprovePresentation(name: "another device", kind: nil, person: person, rows: [])
        #expect(empty.question == "another device is signing in to a server you’re not signed in to.")
    }
}

private actor ApprovalGate: HTTPTransport {
    private var sent: [URLRequest] = []
    private var pending: [(URLRequest, CheckedContinuation<(Data, HTTPURLResponse), any Error>)] = []
    private var released = false
    var count: Int { sent.count }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        sent.append(request)
        if released { return answer(request) }
        return try await withCheckedThrowingContinuation { pending.append((request, $0)) }
    }

    private func answer(_ request: URLRequest) -> (Data, HTTPURLResponse) {
        (Data("true".utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }

    func release() {
        released = true
        for (request, continuation) in pending { continuation.resume(returning: answer(request)) }
        pending = []
    }
}

extension ApproveModelTests {
    @Test func bothApprovalsStartBeforeEitherCompletesAndADoubleTapSendsNothingMore() async throws {
        let gate = ApprovalGate()
        let model = ApproveModel(link: try approvalLink(), servers: approvalServers(gate), people: [:])
        let work = Task { await model.approve() }
        for _ in 0..<20_000 {
            if await gate.count == 2 { break }
            await Task.yield()
        }
        #expect(await gate.count == 2)
        #expect(model.presentation.phase == .working)
        #expect(model.presentation.approvalAccessibilityValue == "Approving")
        await model.approve()
        #expect(await gate.count == 2)
        await gate.release()
        await work.value
        #expect(model.presentation.phase == .done)
    }
}
