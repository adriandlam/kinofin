import Foundation
import Security
import KinofinTestSupport
import Testing

@testable import KinofinKit

@Test func tokenRoundTrip() async {
    let keychain = FakeKeychain()
    let store = CredentialStore(keychain: keychain, service: "test")
    #expect(await store.save("T1", for: "s1/u1") == .keychain)
    let again = CredentialStore(keychain: keychain, service: "test")
    #expect(await again.token(for: "s1/u1") == "T1")
    await again.remove(for: "s1/u1")
    #expect(await again.token(for: "s1/u1") == nil)
}

@Test func unreadableKeychainLosesSignIn() async {
    let keychain = FakeKeychain()
    _ = CredentialStore(keychain: keychain, service: "test")
    #expect(keychain.add(service: "test", account: "s1/u1", data: Data("T1".utf8)))
    keychain.readFailure = .unreadable(-25293)
    let store = CredentialStore(keychain: keychain, service: "test")
    #expect(await store.token(for: "s1/u1") == nil)
    #expect(await store.lostSavedSignIn)
}

@Test func failedAddKeepsTokenInMemory() async {
    let keychain = FakeKeychain()
    keychain.addSucceeds = false
    let store = CredentialStore(keychain: keychain, service: "test")
    #expect(await store.save("T1", for: "s1/u1") == .memoryOnly)
    #expect(await store.token(for: "s1/u1") == "T1")
}

@Test func lockedKeychainKeepsSignIn() async {
    let keychain = FakeKeychain()
    #expect(keychain.add(service: "test", account: "s1/u1", data: Data("T1".utf8)))
    keychain.readFailure = .locked
    let store = CredentialStore(keychain: keychain, service: "test")
    #expect(await store.token(for: "s1/u1") == nil)
    #expect(await !store.lostSavedSignIn)
    #expect(keychain.items["test|s1/u1"] == Data("T1".utf8))
    keychain.readFailure = nil
    #expect(await store.token(for: "s1/u1") == "T1")
}

/// The Mac drops any unreadable item; iPhone and iPad only one the keychain can't decode or refuses, keeping it through
/// a passing failure.
@Test func onlyAnUnusableItemIsDroppedOnThePhone() {
    #expect(CredentialStore.unusable(.unreadable(-25293), phone: false))
    #expect(CredentialStore.unusable(.unreadable(errSecNotAvailable), phone: false))
    #expect(CredentialStore.unusable(.unreadable(errSecDecode), phone: true))
    #expect(CredentialStore.unusable(.unreadable(errSecAuthFailed), phone: true))
    #expect(!CredentialStore.unusable(.unreadable(errSecNotAvailable), phone: true))
    #expect(!CredentialStore.unusable(.unreadable(-34018), phone: true))
    #expect(!CredentialStore.unusable(.locked, phone: true) && !CredentialStore.unusable(.notFound, phone: false))
}

/// A sign-in the Keychain refused says so to whoever saved it.
@Test func aRefusedSaveIsReportedByTheAccountStore() async throws {
    let keychain = FakeKeychain()
    keychain.addSucceeds = false
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: keychain, service: "test"))
    let account = Account(serverID: "s1", serverName: "Bristol", baseURL: URL(string: "https://s1.example.com")!, userID: "u1",
        userName: "alex", primaryImageTag: nil)
    #expect(await store.add(account, token: "T1") == .memoryOnly)
    keychain.addSucceeds = true
    #expect(await store.add(account, token: "T1") == .keychain)
}
