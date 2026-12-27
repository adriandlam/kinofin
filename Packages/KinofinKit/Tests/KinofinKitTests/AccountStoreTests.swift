import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit

private func account(server: String = "s1", user: String = "u1", name: String = "alex") -> Account {
    Account(
        serverID: server, serverName: "Example", baseURL: URL(string: "https://jellyfin.example.com")!,
        userID: user, userName: name, primaryImageTag: nil)
}

@Test func addThenLoad() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "accounts.json")
    let keychain = FakeKeychain()
    let store = AccountStore(file: file, credentials: CredentialStore(keychain: keychain, service: "test"))
    await store.add(account(), token: "T1")
    let again = AccountStore(file: file, credentials: CredentialStore(keychain: keychain, service: "test"))
    #expect(await again.accounts() == [account()])
    #expect(await again.token(for: account()) == "T1")
    #expect(account().id == "s1/u1")
}

@Test func savingAnAccountKeepsUnreadableAccountsFile() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "accounts.json")
    let damaged = Data("[{".utf8)
    try damaged.write(to: file)
    let credentials = CredentialStore(keychain: FakeKeychain(), service: "test")
    let store = AccountStore(file: file, credentials: credentials)
    #expect(await store.accounts().isEmpty)
    await store.add(account(), token: "T1")

    #expect(await AccountStore(file: file, credentials: credentials).accounts() == [account()])
    #expect(try Data(contentsOf: file.appendingPathExtension("unreadable")) == damaged)
}

/// Only the error iOS gives before the phone's first unlock ends the app: any other one would keep it from ever opening.
@Test func onlyALockedPhoneMeansLocked() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "accounts.json")
    #expect(!AccountStore.isLocked(file: file))
    try Data("[{".utf8).write(to: file)
    #expect(!AccountStore.isLocked(file: file))
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
    #expect(!AccountStore.isLocked(file: file))
    #expect(
        AccountStore.isLocked(file: file) { _ in
            errno = EPERM
            return -1
        })
}

@Test func fileHasNoToken() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "accounts.json")
    let store = AccountStore(file: file, credentials: CredentialStore(keychain: FakeKeychain(), service: "test"))
    await store.add(account(), token: "T1")
    let text = try String(contentsOf: file, encoding: .utf8)
    #expect(!text.contains("T1"))
    #expect(text.contains("alex"))
}

@Test func sameServerReplaces() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = AccountStore(
        file: folder.appending(path: "accounts.json"),
        credentials: CredentialStore(keychain: FakeKeychain(), service: "test"))
    await store.add(account(name: "alex"), token: "T1")
    await store.add(account(name: "Alex"), token: "T2")
    #expect(await store.accounts().map(\.userName) == ["Alex"])
    #expect(await store.token(for: account()) == "T2")
    await store.add(account(server: "s2"), token: "T3")
    #expect(await store.accounts().count == 2)
    await store.remove(account())
    #expect(await store.accounts().map(\.serverID) == ["s2"])
    #expect(await store.token(for: account()) == nil)
}

@Test func lostKeychainNeedsSignIn() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "accounts.json")
    let keychain = FakeKeychain()
    await AccountStore(file: file, credentials: CredentialStore(keychain: keychain, service: "test"))
        .add(account(), token: "T1")
    keychain.readFailure = .unreadable(-25293)
    let again = AccountStore(file: file, credentials: CredentialStore(keychain: keychain, service: "test"))
    #expect(await again.token(for: account()) == nil)
    #expect(await again.accounts() == [account()])
}

/// iOS keeps an app's Keychain items when the app is deleted. Installed again, it had whoever used it before signed in to
/// Trakt and Seerr.
@Test func aFreshInstallFindsNoOldSignIns() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "accounts.json")
    let keychain = FakeKeychain()
    func signIns() -> Set<String> { Set(keychain.items.keys) }
    _ = keychain.add(service: "kinofin", account: "trakt", data: Data("a".utf8))
    _ = keychain.add(service: "another app", account: "trakt", data: Data("b".utf8))
    AccountStore.forgetLastInstall(file: file, keychain: keychain, service: "kinofin")
    #expect(signIns() == ["another app|trakt"])

    // Signed in here, and later signed out of everything but Seerr's page: the file is there, and nothing is touched.
    _ = keychain.add(service: "kinofin", account: "trakt", data: Data("a".utf8))
    try Data("[]".utf8).write(to: file)
    AccountStore.forgetLastInstall(file: file, keychain: keychain, service: "kinofin")
    #expect(signIns() == ["another app|trakt", "kinofin|trakt"])

    // A damaged file is set aside, and there is none at the next launch: still somebody's Kinofin.
    try Data("{".utf8).write(to: file)
    #expect(await AccountStore(file: file, credentials: CredentialStore(keychain: keychain)).accounts().isEmpty)
    #expect(!FileManager.default.fileExists(atPath: file.path))
    AccountStore.forgetLastInstall(file: file, keychain: keychain, service: "kinofin")
    #expect(signIns() == ["another app|trakt", "kinofin|trakt"])
}
