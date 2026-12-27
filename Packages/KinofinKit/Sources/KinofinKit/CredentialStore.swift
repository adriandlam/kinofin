// Adapted from Loupe, the maintainer's own earlier app.
import Foundation
import Security

public enum KeychainError: Error, Equatable, Sendable {
    case notFound
    case unreadable(OSStatus)
    /// The phone, or the Mac's login keychain, is locked and the item can't be read yet. It is still there.
    case locked
}

public protocol KeychainAccess: Sendable {
    /// Must never show a system prompt.
    func read(service: String, account: String) -> Result<Data, KeychainError>
    func add(service: String, account: String, data: Data) -> Bool
    func delete(service: String, account: String)
    func deleteAll(service: String)
}

public struct LoginKeychain: KeychainAccess {
    private let log = KinofinLog(category: "keychain")

    public init() {}

    private func query(_ service: String, _ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    public func read(service: String, account: String) -> Result<Data, KeychainError> {
        var q = query(service, account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        #if os(macOS)
        // A rebuilt app with a new signature must not get a password prompt; it reads as "lost" instead.
        SecKeychainSetUserInteractionAllowed(false)
        defer { SecKeychainSetUserInteractionAllowed(true) }
        #endif
        #if os(iOS)
        q[kSecReturnAttributes as String] = true
        #endif
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data { return .success(data) }
        #if os(iOS)
        if status == errSecInteractionNotAllowed { return .failure(.locked) }
        if status == errSecSuccess, let item = result as? [String: Any], let data = item[kSecValueData as String] as? Data {
            // Items saved before AfterFirstUnlock was set move to it, so a locked phone can still read them.
            if item[kSecAttrAccessible as String] as? String != kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String {
                SecItemUpdate(query(service, account) as CFDictionary, Self.accessible as CFDictionary)
            }
            return .success(data)
        }
        #endif
        #if os(macOS)
        // Locked (on sleep, say), it refuses every item, as it does one saved by a build signed another way. These are still
        // in it, for when it is unlocked.
        var keychain = SecKeychainStatus()
        if status != errSecItemNotFound, SecKeychainGetStatus(nil, &keychain) == errSecSuccess,
            keychain & kSecUnlockStateStatus == 0
        { return .failure(.locked) }
        #endif
        if status != errSecItemNotFound {
            // A sign-in that reads as lost otherwise says nothing; usually a build signed another way saved it.
            log.error("A saved sign-in couldn't be read: OSStatus \(status, privacy: .public)")
        }
        return .failure(status == errSecItemNotFound ? .notFound : .unreadable(status))
    }

    #if os(iOS)
    /// Background playback runs with the phone locked; WhenUnlocked (the default) would refuse every read then.
    private static var accessible: [String: Any] { [kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly] }
    #endif

    public func add(service: String, account: String, data: Data) -> Bool {
        var q = query(service, account)
        q[kSecValueData as String] = data
        #if os(iOS)
        q.merge(Self.accessible) { $1 }
        var status = SecItemAdd(q as CFDictionary, nil)
        if status == errSecDuplicateItem {
            // Overwrite in place: the old token stays until the new one is stored.
            var change = Self.accessible
            change[kSecValueData as String] = data
            status = SecItemUpdate(query(service, account) as CFDictionary, change as CFDictionary)
        }
        #else
        let status = SecItemAdd(q as CFDictionary, nil)
        #endif
        if status != errSecSuccess { log.error("A sign-in couldn't be saved: OSStatus \(status, privacy: .public)") }
        return status == errSecSuccess
    }

    public func delete(service: String, account: String) {
        SecItemDelete(query(service, account) as CFDictionary)
    }

    public func deleteAll(service: String) {
        SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service] as CFDictionary)
    }
}

/// Access tokens by account key ("<serverID>/<userID>"), stored as UTF-8 in the login keychain.
public actor CredentialStore {
    public enum Persistence: Equatable, Sendable { case keychain, memoryOnly }
    public static let defaultService = KinofinInfo.bundleIdentifier

    private let keychain: any KeychainAccess
    private let service: String
    private var memory: [String: String] = [:]
    /// A saved sign-in existed but could not be read.
    public private(set) var lostSavedSignIn = false

    public init(keychain: any KeychainAccess, service: String = CredentialStore.defaultService) {
        self.keychain = keychain
        self.service = service
    }

    public func token(for key: String) -> String? {
        if let held = memory[key] { return held }
        switch keychain.read(service: service, account: key) {
        case .success(let data): return String(data: data, encoding: .utf8)
        case .failure(.notFound), .failure(.locked): return nil
        case .failure(let error):
            // Kept for the next read unless it can't be used: a passing failure mustn't cost a sign-in.
            guard Self.unusable(error, phone: Self.phone) else { return nil }
            lostSavedSignIn = true
            keychain.delete(service: service, account: key)
            return nil
        }
    }

    #if os(iOS)
    static let phone = true
    #else
    static let phone = false
    #endif

    /// The Mac: any unreadable item, usually saved by a build signed another way, which no later read gets past.
    /// iPhone and iPad: only data the keychain can't decode, or an item it refuses outright; anything else (the
    /// keychain not ready yet, its daemon restarting) is transient, and the item stays.
    static func unusable(_ error: KeychainError, phone: Bool) -> Bool {
        guard case .unreadable(let status) = error else { return false }
        return !phone || status == errSecDecode || status == errSecAuthFailed
    }

    /// A token the keychain refuses still works until the app quits.
    public func save(_ token: String, for key: String) -> Persistence {
        #if os(macOS)
        keychain.delete(service: service, account: key)
        #endif
        if keychain.add(service: service, account: key, data: Data(token.utf8)) {
            memory[key] = nil
            return .keychain
        }
        memory[key] = token
        return .memoryOnly
    }

    public func remove(for key: String) {
        memory[key] = nil
        keychain.delete(service: service, account: key)
    }
}
