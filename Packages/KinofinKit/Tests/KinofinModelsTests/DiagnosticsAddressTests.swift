import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit
@testable import KinofinModels

/// What was typed as a server's address isn't in a report, however an error spells it: that server was never saved, and
/// a line alone doesn't say that "leeds" is one.
@MainActor @Suite struct DiagnosticsAddressTests {
    /// The report of somebody with no server, made after `typed` came to nothing, with `lines` in the log.
    private func report(typed: String, _ lines: [String]) async -> [String] {
        let model = FirstRunModel(
            start: .enterAddress, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"),
            transport: FakeTransport { _ in throw JellyfinError.unreachable },
            prefs: Preferences(defaults: testDefaults(suiteName: "diagnostics-\(UUID().uuidString)")!), discover: nil,
            sleep: { _ in }, signedIn: { _, _ in }, finish: {}, openSignInPage: { SystemSignInPage($0) })
        model.address = typed
        await model.next()
        #expect(model.refusal != nil)
        let text = await DiagnosticsReport.make(servers: [], hosts: [], play: nil, log: { lines })
        return text.components(separatedBy: "Recent errors:\n").last?.split(separator: "\n").map(String.init) ?? []
    }

    @Test func aNameWithoutADot() async {
        let lines = await report(
            typed: "leeds",
            [
                "Couldn't find Leeds", "leeds:8096 refused", "host=leeds, port=8096", "leeds.local is there",
                "leedsbury isn't it",
            ])
        #expect(
            lines == [
                "Couldn't find <server>", "<server>:8096 refused", "host=<server>, port=8096",
                "<server>.local is there",
                "leedsbury isn't it",
            ])
    }

    @Test(arguments: [
        "york.local", "york.local:8096", " http://York.local:8096/ ", "https://york.local/web/index.html#/home",
    ])
    func aNameOnThisNetwork(typed: String) async {
        let lines = await report(
            typed: typed, ["york.local didn't answer", "Bonjour lost \"york.local.\"", "http://york.local:8096/Items"])
        #expect(lines == ["<server> didn't answer", "Bonjour lost \"<server>.\"", "<server>/Items"])
    }

    /// Also spelled in another way than it was typed, as the system does.
    @Test(arguments: ["[fd12:3456::a1]:8096", "http://[FD12:3456:0:0:0:0:0:A1]"]) func anIPv6Address(typed: String)
        async
    {
        let lines = await report(
            typed: typed,
            [
                "10:21:03 player: http://[fd12:3456::a1]:8096/Items failed", "Connection to fd12:3456::a1.8096 refused",
                "[fd12:3456::a1]:8096 timed out", "fd12:3456:0:0:0:0:0:a1, port 8096",
            ])
        #expect(
            lines.map { $0.replacing("<address>", with: "<server>") } == [
                "10:21:03 player: <server>/Items failed", "Connection to <server>.8096 refused",
                "[<server>]:8096 timed out",
                "<server>, port 8096",
            ])
    }

    /// A tunnel's secret can be in the path. An error quotes the address with it, or only the path.
    @Test func thePathCanBeASecret() async {
        let lines = await report(
            typed: "https://bath.example.com:8443/t0p-s3cret/geheim%20pfad/",
            [
                "NSErrorFailingURLStringKey=https://bath.example.com:8443/t0p-s3cret/geheim%20pfad/System/Info/Public",
                "bath.example.com has no /T0P-s3cret", "nothing at \"geheim pfad\"",
            ])
        #expect(
            lines == [
                "NSErrorFailingURLStringKey=<server>/<server>/<server>/System/Info/Public", "<server> has no /<server>",
                "nothing at \"<server>\"",
            ])
    }

    /// In its own letters, and in those it is looked up by.
    @Test func aNameWithAnUmlaut() async {
        let lines = await report(
            typed: "zürich.example.com", ["xn--zrich-kva.example.com is off", "zürich.example.com is off"])
        #expect(lines == ["<server> is off", "<server> is off"])
    }

    /// Whole words only: a server called "home" costs a report no more than that word.
    @Test func aCommonWordLeavesTheRest() {
        let line = "media: multimedia at home, homepage of media-1, Home.media"
        #expect(
            DiagnosticsReport.scrub(line, hosts: ["home", "media"])
                == "<server>: multimedia at <server>, homepage of <server>-1, <server>.<server>")
        // What looks like a pattern is none.
        #expect(DiagnosticsReport.scrub("a.b axb (", hosts: ["a.b", "("]) == "<server> axb <server>")
    }

    /// A server's path is often a word of its name, and comes first or last: the name still goes whole. A crash's payload
    /// is JSON, where a line break is "\n" and that n no part of the name after it.
    @Test(arguments: [["jellyfin", "jellyfin.example.com", "nas"], ["nas", "jellyfin.example.com", "jellyfin"]])
    func aCrashLosesTheWholeName(hosts: [String]) async {
        let reason = #"jellyfin.example.com down\njellyfin.example.com, \tnas\r\nnas, \\nas, banana"#
        #expect(
            await CrashReports.text(diagnostics: "", payloads: [Data(reason.utf8)], hosts: hosts)
                == "\nCrash report 1 of 1:\n"
                + #"<server> down\n<server>, \t<server>\r\n<server>, \\<server>, banana"# + "\n")
    }

    /// Only addresses are taken for one: not a time, a fingerprint, or a name in code.
    @Test func whatHasColonsIsMostlyNoAddress() {
        for line in [
            "10:21:03 servers: status:404", "aa:bb:cc:dd:ee:ff", "std::bad_alloc, dav1d::feed", "Playback::",
            "{\"a\":1}",
        ] {
            #expect(DiagnosticsReport.scrub(line, hosts: []) == line)
        }
        #expect(
            DiagnosticsReport.scrub("::1, fe80::1%en0: ::ffff:192.168.1.5", hosts: [])
                == "<address>, <address>%en0: <address>:<address>")
    }

    /// Nobody signed in, so nobody is asked: it says so, and takes none of the three seconds a server gets. Off the main
    /// actor, where the rest of the suite stands in line for as long.
    @Test nonisolated func aReportNeedsNoServer() async {
        let began = ContinuousClock.now
        let text = await DiagnosticsReport.make(servers: [], hosts: [], play: nil, log: { [] })
        #expect(ContinuousClock.now - began < .seconds(3))
        #expect(
            text.hasPrefix("Kinofin ") && !text.contains("Server 1")
                && text.hasSuffix("Playback: nothing yet\n\nRecent errors: none\n"))
    }

    /// Signed out, somebody is back at first run, and this run's log still has what went wrong before.
    @Test func aServerSignedOutOfIsLeftOutToo() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let host = "edinburgh-\(UUID().uuidString.prefix(8).lowercased())"
        let store = AccountStore(
            file: folder.appending(path: "accounts.json"),
            credentials: CredentialStore(keychain: FakeKeychain(), service: "t"))
        await store.add(
            Account(
                serverID: "s1", serverName: "Edinburgh", baseURL: URL(string: "http://\(host):8096")!, userID: "u1",
                userName: "alex", primaryImageTag: nil), token: "T1")
        let session = SignedInAccounts(
            accounts: store, identity: ClientIdentity(deviceID: "D1", deviceName: "iPhone"),
            transport: FakeTransport { _ in (404, Data()) }, discover: nil, sleep: { _ in await Task.yield() })
        await session.load()
        await session.signOut(session.savedAccounts)
        #expect(session.phase == .firstRun)
        let text = await DiagnosticsReport.make(servers: [], hosts: [], play: nil, log: { ["\(host) refused"] })
        #expect(text.hasSuffix("Recent errors:\n<server> refused\n"))
    }

    /// A saved server's path is left out as well, once the typing is long gone.
    @Test func aSavedPathIsLeftOutToo() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "accounts.json")
        var account = Account(
            serverID: "s1", serverName: "Cardiff", baseURL: URL(string: "https://cardiff.example.com/k3y/jellyfin")!,
            userID: "u1",
            userName: "alex", primaryImageTag: nil)
        account.addresses = [URL(string: "http://cardiff.local:8096")!]
        await AccountStore(file: file, credentials: CredentialStore(keychain: FakeKeychain(), service: "t")).add(
            account, token: "T1")
        #expect(
            Set(AccountStore.savedHosts(file: file)).isSuperset(of: [
                "cardiff.example.com", "k3y", "jellyfin", "cardiff.local",
            ]))
    }
}
