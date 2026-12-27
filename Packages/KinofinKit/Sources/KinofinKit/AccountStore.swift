import Foundation

/// A user signed in to one server. The token lives in the keychain, never here.
public struct Account: Codable, Hashable, Identifiable, Sendable {
    public let serverID: String
    /// What the server calls itself; Settings can rename it later.
    public var serverName: String
    /// The address in use: the last one signed in at, or the one that answered first.
    public var baseURL: URL
    /// Every address this server has been reached at, home and away, oldest first. Jellyfin never says its other
    /// addresses, so the app keeps each one it is given.
    public var addresses: [URL]
    public let userID: String
    public var userName: String
    public var primaryImageTag: String?
    /// Whose sign-in it is: a person can have another name on each server. nil only as read from a file of builds up to
    /// 23, which doesn't say; `SignedInAccounts` settles it.
    public var person: String?
    /// Each certificate the person trusted, by address (`ServerAccess`). nil for nearly everybody.
    package var certificates: [String: KeptCertificate]?
    /// The server's custom headers are in the Keychain, which is asked only where there are some.
    package var hasHeaders: Bool?

    public var id: String { "\(serverID)/\(userID)" }

    /// Names are the same in any case of letters, as Jellyfin takes them.
    public func belongs(to name: String) -> Bool { (person ?? userName).caseInsensitiveCompare(name) == .orderedSame }

    /// The user's picture on the server, when they have one.
    public func face(maxWidth: Int) -> ImageRef? {
        primaryImageTag.map { ImageRef(serverID: serverID, itemID: userID, kind: .user, tag: $0, maxWidth: maxWidth) }
    }

    public init(
        serverID: String, serverName: String, baseURL: URL, userID: String, userName: String,
        primaryImageTag: String?
    ) {
        self.serverID = serverID
        self.serverName = serverName
        self.baseURL = baseURL
        addresses = [baseURL]
        self.userID = userID
        self.userName = userName
        self.primaryImageTag = primaryImageTag
        person = userName
    }

    enum CodingKeys: String, CodingKey {
        case serverID, serverName, baseURL, addresses, userID, userName, primaryImageTag, person, certificates, hasHeaders
    }

    /// Files written before `addresses` existed hold only `baseURL`.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        serverID = try c.decode(String.self, forKey: .serverID)
        serverName = try c.decode(String.self, forKey: .serverName)
        baseURL = try c.decode(URL.self, forKey: .baseURL)
        addresses = try c.decodeIfPresent([URL].self, forKey: .addresses) ?? [baseURL]
        userID = try c.decode(String.self, forKey: .userID)
        userName = try c.decode(String.self, forKey: .userName)
        primaryImageTag = try c.decodeIfPresent(String.self, forKey: .primaryImageTag)
        person = try c.decodeIfPresent(String.self, forKey: .person)
        certificates = try c.decodeIfPresent([String: KeptCertificate].self, forKey: .certificates)
        hasHeaders = try c.decodeIfPresent(Bool.self, forKey: .hasHeaders)
    }
}

/// A certificate the person trusted at one address.
package struct KeptCertificate: Codable, Hashable, Sendable {
    package let fingerprint: String
    /// The server has shown one there since that everybody trusts, and this one is no longer taken by itself: whoever has
    /// its key by then could go on using it. It is only asked about, as the server may show it again: at home, where the
    /// same address can lead past the proxy that has the other one.
    package var isFormer = false
}

/// Signed-in accounts in a JSON file; their tokens in `CredentialStore`. One account per server and user.
public actor AccountStore {
    public static var defaultFile: URL {
        ApplicationData.directory.appending(path: "accounts.json")
    }

    private let file: JSONFile<[Account]>
    private let credentials: CredentialStore
    private var list: [Account]

    public init(file: URL = AccountStore.defaultFile, credentials: CredentialStore) {
        self.file = JSONFile(file)
        self.credentials = credentials
        list = self.file.load() ?? []
        // At once, not with the headers: iOS starts Kinofin in the background to ask about a download's certificate.
        for (address, kept) in list.flatMap({ $0.certificates ?? [:] }) where !kept.isFormer {
            if let url = URL(string: address) { ServerAccess.trust(kept.fingerprint, at: url) }
        }
    }

    public func accounts() -> [Account] { list }

    /// The saved accounts are there but won't open yet: iOS refuses every file until the phone is first unlocked after
    /// a restart, with EPERM. Any other error is a damaged file, and must not count as this.
    public static func isLocked(
        file: URL = AccountStore.defaultFile, open: (String) -> Int32 = { Darwin.open($0, O_RDONLY) }
    ) -> Bool {
        let descriptor = open(file.path)
        guard descriptor < 0 else {
            close(descriptor)
            return false
        }
        return errno == EPERM
    }

    /// iOS keeps an app's Keychain items when the app is deleted: installed again, it had whoever used it before signed in
    /// to Trakt and Seerr. Without the accounts' file nobody has signed in here, and nothing in there is theirs. A damaged
    /// one, set aside (`JSONFile`), was somebody's here.
    public static func forgetLastInstall(
        file: URL = AccountStore.defaultFile, keychain: any KeychainAccess, service: String = CredentialStore.defaultService
    ) {
        let files = [file, file.appendingPathExtension("unreadable")]
        if !files.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) { keychain.deleteAll(service: service) }
    }

    /// What names any address any saved account was reached at, for diagnostics to scrub: read from the file, no store
    /// needed.
    public static func savedHosts(file: URL = AccountStore.defaultFile) -> [String] {
        let list = JSONFile<[Account]>(file).load() ?? []
        return Array(Set(list.flatMap { [$0.baseURL] + $0.addresses }.flatMap(ServerAddress.names)))
    }

    /// nil when the sign-in was never saved or the keychain can't read it: the account needs signing in again.
    public func token(for account: Account) async -> String? {
        await credentials.token(for: account.id)
    }

    /// Signing in to a server already saved keeps the addresses it had and adds this one. `.memoryOnly` when the
    /// Keychain refused the token: it works until the app quits.
    @discardableResult public func add(_ account: Account, token: String) async -> CredentialStore.Persistence {
        var account = account
        // The same for everybody on a server.
        if let other = list.first(where: { $0.serverID == account.serverID }) {
            (account.certificates, account.hasHeaders) = (other.certificates, other.hasHeaders)
        }
        if let i = list.firstIndex(where: { $0.id == account.id }) {
            account.addresses = Self.union(list[i].addresses, account.addresses)
            // A name given in Kinofin outlasts signing in again.
            account.serverName = list[i].serverName
            list[i] = account
        } else {
            list.append(account)
        }
        // An address is for everybody on the server, as one added in Settings is: with one person signed in at the away
        // address, the others still had the server at home only.
        let addresses = Self.union([], list.filter { $0.serverID == account.serverID }.flatMap(\.addresses))
        for i in list.indices where list[i].serverID == account.serverID { list[i].addresses = addresses }
        // One sign-in of a person on a server: the one they had there under another name is somebody else's now.
        let person = account.person ?? account.userName
        for i in list.indices where list[i].serverID == account.serverID && list[i].id != account.id {
            if list[i].belongs(to: person) { list[i].person = list[i].userName }
        }
        let saved = await credentials.save(token, for: account.id)
        let kept = await keepAccess(to: account.baseURL, of: account.serverID)
        write()
        return kept == .keychain ? saved : kept
    }

    /// A saved sign-in was there but couldn't be read, and is gone.
    public func lostSavedSignIn() async -> Bool { await credentials.lostSavedSignIn }

    /// Another way to reach a server: kept beside the others for every account on it. The sign-in stays as it is.
    public func addAddress(_ url: URL, toServer serverID: String) async {
        for i in list.indices where list[i].serverID == serverID {
            list[i].addresses = Self.union(list[i].addresses, [url])
        }
        _ = await keepAccess(to: url, of: serverID)
        write()
    }

    /// One typed wrong, or no longer used, taken away for every account on the server. An account's last one stays: without
    /// it the server couldn't be asked for anything. The one in use gives way to the first of the others.
    public func removeAddress(_ url: URL, fromServer serverID: String) async {
        for i in list.indices where list[i].serverID == serverID && list[i].addresses.count > 1 {
            list[i].addresses.removeAll { $0 == url }
            if list[i].baseURL == url { list[i].baseURL = list[i].addresses[0] }
            trust(nil, at: url, in: i)
        }
        forgetAccess(to: [url])
        write()
        // Nothing is left to send its headers to, and Settings no longer has a row for them.
        let left = list.filter { $0.serverID == serverID }
        if left.contains(where: { $0.hasHeaders == true }),
            !left.contains(where: { $0.addresses.contains { $0.scheme == "https" } })
        {
            _ = await setHeaders([], forServer: serverID)
        }
    }

    // MARK: Login proxies and certificates

    /// No slash: an account's own key, `Account.id`, always has one, and its two halves are whatever a server says they
    /// are. One that called itself "headers" had its token kept in place of another server's headers.
    private static func headersKey(_ serverID: String) -> String { "headers \(serverID)" }

    /// Every server's custom headers, out of the Keychain, before anything is sent there.
    public func loadHeaders() async {
        for account in list where account.hasHeaders == true {
            guard let saved = await credentials.token(for: Self.headersKey(account.serverID)),
                let headers = try? JSONDecoder().decode([ServerHeader].self, from: Data(saved.utf8))
            else { continue }
            for url in account.addresses { ServerAccess.setHeaders(headers, at: url) }
        }
    }

    /// What the login proxy in front of a server wants with every request, at each of its https addresses.
    /// `.memoryOnly` when the Keychain refused them: they work until the app quits.
    public func setHeaders(_ headers: [ServerHeader], forServer serverID: String) async -> CredentialStore.Persistence {
        var saved = CredentialStore.Persistence.keychain
        if headers.isEmpty {
            await credentials.remove(for: Self.headersKey(serverID))
        } else if let json = try? JSONEncoder().encode(headers) {
            saved = await credentials.save(String(decoding: json, as: UTF8.self), for: Self.headersKey(serverID))
        }
        for i in list.indices where list[i].serverID == serverID {
            list[i].hasHeaders = headers.isEmpty ? nil : true
            for url in list[i].addresses { ServerAccess.setHeaders(headers, at: url) }
        }
        write()
        return saved
    }

    /// The certificate the person trusted for one of a server's addresses, and no other there.
    public func trust(_ fingerprint: String, at url: URL, ofServer serverID: String) {
        ServerAccess.trust(fingerprint, at: url)
        for i in list.indices where list[i].serverID == serverID { trust(fingerprint, at: url, in: i) }
        write()
    }

    /// The server shows one there now that everybody trusts (`ServerAccess.answer`), so the next launch doesn't take the
    /// old one again.
    package func dropCertificate(at url: URL) {
        let held = list.indices.filter { list[$0].certificates?[url.absoluteString]?.isFormer == false }
        guard !held.isEmpty else { return }
        for i in held { list[i].certificates?[url.absoluteString]?.isFormer = true }
        write()
    }

    private func trust(_ fingerprint: String?, at url: URL, in i: Int) {
        var certificates = list[i].certificates ?? [:]
        certificates[url.absoluteString] = fingerprint.map { KeptCertificate(fingerprint: $0) }
        list[i].certificates = certificates.isEmpty ? nil : certificates
    }

    /// What was typed and trusted on the way to `url` is its server's from here on, and what the server's proxy wants
    /// goes to a new address of it too.
    private func keepAccess(to url: URL, of serverID: String) async -> CredentialStore.Persistence {
        if let fingerprint = ServerAccess.passing(at: url) {
            ServerAccess.trust(fingerprint, at: url)
            for i in list.indices where list[i].serverID == serverID { trust(fingerprint, at: url, in: i) }
        }
        let headers = ServerAccess.headers(at: url)
        if !headers.isEmpty { return await setHeaders(headers, forServer: serverID) }
        if list.contains(where: { $0.serverID == serverID && $0.hasHeaders == true }) { await loadHeaders() }
        return .keychain
    }

    /// Of addresses given up: once the request that signs out there has gone, as it still has to pass the proxy. What
    /// another server at the same address uses stays.
    public func forgetAccess(to urls: [URL]) {
        let used = Set(list.flatMap(\.addresses).compactMap(RedirectPolicy.origin))
        for url in urls where RedirectPolicy.origin(url).map(used.contains) != true {
            ServerAccess.setHeaders([], at: url)
            ServerAccess.trust(nil, at: url)
        }
    }

    /// Another service's key (Seerr's), kept in the Keychain beside the sign-ins; nil removes it.
    public func secret(for key: String) async -> String? { await credentials.token(for: key) }

    public func setSecret(_ value: String?, for key: String) async {
        if let value { _ = await credentials.save(value, for: key) } else { await credentials.remove(for: key) }
    }

    /// Settings › Servers › Details' Name: a name in Kinofin only; the server is never told.
    public func rename(server serverID: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        for i in list.indices where list[i].serverID == serverID { list[i].serverName = trimmed }
        write()
    }

    /// Whose each sign-in is (account ID → person), for a file that doesn't say.
    public func setPeople(_ people: [String: String]) {
        for i in list.indices { list[i].person = people[list[i].id] ?? list[i].person ?? list[i].userName }
        write()
    }

    /// The address that answered first becomes the one in use.
    public func use(_ url: URL, forServer serverID: String) {
        for i in list.indices where list[i].serverID == serverID && list[i].addresses.contains(url) {
            list[i].baseURL = url
        }
        write()
    }

    private static func union(_ a: [URL], _ b: [URL]) -> [URL] {
        b.reduce(into: a) { if !$0.contains($1) { $0.append($1) } }
    }

    public func remove(_ account: Account) async {
        list.removeAll { $0.id == account.id }
        await credentials.remove(for: account.id)
        // The server's last sign-in takes its headers along; the caller forgets them (`forgetAccess`).
        if account.hasHeaders == true, !list.contains(where: { $0.serverID == account.serverID }) {
            await credentials.remove(for: Self.headersKey(account.serverID))
        }
        write()
    }

    private func write() {
        file.save(list)
    }
}
