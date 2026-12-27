import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit

private let lan = URL(string: "http://192.168.1.20:8096")!
private let remote = URL(string: "https://jellyfin.example.com")!

private func store(_ folder: URL) -> AccountStore {
    AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain(), service: "t"))
}

private func account(_ url: URL) -> Account {
    Account(serverID: "s1", serverName: "home", baseURL: url, userID: "u1", userName: "alex", primaryImageTag: nil)
}

@Test func signingInAgainKeepsAddresses() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let accounts = store(folder)
    await accounts.add(account(lan), token: "T1")
    await accounts.add(account(remote), token: "T2")
    let saved = try #require(await accounts.accounts().first)
    #expect(await accounts.accounts().count == 1)
    #expect(saved.addresses == [lan, remote] && saved.baseURL == remote)
}

@Test func addAddressKeepsToken() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let accounts = store(folder)
    await accounts.add(account(lan), token: "T1")
    await accounts.addAddress(remote, toServer: "s1")
    let saved = try #require(await accounts.accounts().first)
    #expect(saved.addresses == [lan, remote] && saved.baseURL == lan)
    #expect(await accounts.token(for: saved) == "T1")
    // Kept across launches.
    #expect(await store(folder).accounts().first?.addresses == [lan, remote])
}

/// Somebody signing in at another address brings it for everybody on the server: away from home it was reached for them
/// alone. Another server's people keep to theirs.
@Test func anAddressSignedInAtIsEverybodysThere() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let accounts = store(folder)
    let other = URL(string: "https://edinburgh.example.com")!
    await accounts.add(account(lan), token: "T1")
    for (server, url, user) in [("s2", other, "alex"), ("s1", remote, "sam")] {
        let account = Account(
            serverID: server, serverName: server, baseURL: url, userID: user, userName: user, primaryImageTag: nil)
        await accounts.add(account, token: "T-\(user)")
    }
    // Kept across launches.
    let saved = await store(folder).accounts()
    #expect(saved.map(\.addresses) == [[lan, remote], [other], [lan, remote]])
    #expect(saved.map(\.baseURL) == [lan, other, remote])
}

/// An address typed wrong can go. The one in use gives way to another, for everyone on the server; the last one stays.
@Test func removeAddressKeepsTheLastOne() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let accounts = store(folder)
    await accounts.add(account(lan), token: "T1")
    await accounts.add(Account(serverID: "s1", serverName: "home", baseURL: remote, userID: "u2", userName: "sam", primaryImageTag: nil), token: "T2")
    await accounts.addAddress(remote, toServer: "s1")
    await accounts.removeAddress(lan, fromServer: "s1")
    #expect(await accounts.accounts().map(\.addresses) == [[remote], [remote]])
    #expect(await accounts.accounts().map(\.baseURL) == [remote, remote])
    await accounts.removeAddress(remote, fromServer: "s1")
    // Kept across launches, the sign-in with it.
    let saved = await store(folder).accounts()
    #expect(saved.map(\.addresses) == [[remote], [remote]])
    #expect(await accounts.token(for: saved[0]) == "T1")
}

@Test func oldAccountsFileDecodes() throws {
    let json = #"[{"serverID":"s1","serverName":"home","baseURL":"http://192.168.1.20:8096","userID":"u1","userName":"alex"}]"#
    let decoded = try JSONDecoder().decode([Account].self, from: Data(json.utf8))
    #expect(decoded.first?.addresses == [lan])
}

@Test func localNetworkAddresses() {
    for local in ["http://192.168.1.20:8096", "http://10.0.0.5", "http://172.20.1.1", "http://169.254.1.1", "http://nas.local:8096", "http://jellyfin:8096", "http://[fe80::1]:8096", "http://[fd00::2]"] {
        #expect(ServerAddress.isLocalNetwork(URL(string: local)!), "\(local)")
    }
    // A tailnet address (100.64.0.0/10) and public names work away from home.
    for anywhere in ["https://jellyfin.example.com", "http://8.8.8.8", "http://172.32.0.1", "http://100.101.102.103:8096"] {
        #expect(!ServerAddress.isLocalNetwork(URL(string: anywhere)!), "\(anywhere)")
    }
}

/// http is tried for a bare address only where it can't cross the internet: a private IP, a ".local" name, the
/// tailnet. Never a dotless name, which a network's search domain can send anywhere, and never a public name.
@Test func plainHTTPOnlyForPrivateAddresses() {
    for ok in ["https://192.168.1.20:8096", "https://nas.local:8096", "https://100.101.102.103:8096", "https://box.tail1234.ts.net"] {
        #expect(ServerAddress.allowsPlainHTTP(URL(string: ok)!), "\(ok)")
    }
    for no in ["https://jellyfin:8096", "https://jellyfin.example.com", "https://8.8.8.8", "https://100.128.0.1"] {
        #expect(!ServerAddress.allowsPlainHTTP(URL(string: no)!), "\(no)")
    }
}
