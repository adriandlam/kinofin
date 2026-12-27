import CryptoKit
import Foundation

/// The pages somebody opened, kept to be read while their server is away: each title as that server last gave it to
/// them, and a show's episodes. In Caches, so the system may take them back.
public struct PageStore: Sendable {
    private let files: DiskCache

    public init(directory: URL = DiskCache.directory("pages"), byteLimit: Int = 100_000_000) {
        files = DiskCache(directory: directory, byteLimit: byteLimit)
    }

    /// Read where it is asked for: a film's page has it in its first frame. nil for one never kept, and for a file that
    /// no longer reads.
    public func item(_ id: String, server: String, user: String) -> BaseItem? {
        read(Self.name(id, server, user))
    }

    /// A long show's take a while to read: never ask on the main actor.
    public func episodes(of show: String, server: String, user: String) -> [BaseItem]? {
        read(Self.name(show, server, user) + Self.episodes)
    }

    public func keep(_ item: BaseItem, server: String, user: String) async {
        await write(item, Self.name(item.id, server, user))
    }

    public func keep(_ episodes: [BaseItem], of show: String, server: String, user: String) async {
        await write(episodes, Self.name(show, server, user) + Self.episodes)
    }

    /// One title, a show with its episodes: its server no longer has it.
    public func forget(_ id: String, server: String, user: String) async {
        await files.remove(prefix: Self.name(id, server, user))
    }

    /// Everything `user` opened on `server`: they signed out.
    public func forget(server: String, user: String) async {
        await files.remove(prefix: Self.owner(server, user))
    }

    public func removeAll() async { await files.removeAll() }
    public func byteCount() async -> Int { await files.byteCount() }

    private func read<Value: Decodable>(_ name: String) -> Value? {
        files.file(named: name).flatMap { try? JellyfinJSON.decoder.decode(Value.self, from: $0) }
    }

    private func write(_ value: some Encodable, _ name: String) async {
        guard let data = try? JellyfinJSON.encoder.encode(value) else { return }
        await files.store(data, named: name)
    }

    private static let episodes = "-episodes"

    /// Says nothing to who reads the folder. Whose it is comes first, so a sign-out finds all of theirs by it.
    private static func name(_ id: String, _ server: String, _ user: String) -> String {
        owner(server, user) + "-" + hash("\(server)/\(user)/\(id)")
    }

    private static func owner(_ server: String, _ user: String) -> String { hash("\(server)/\(user)") }

    private static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}
