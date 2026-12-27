// Adapted from Loupe, the maintainer's own earlier app.
import Foundation

/// Files by name in Caches, the oldest removed first once past `byteLimit`: the pictures, and in a folder of its own
/// the pages kept for reading (`PageStore`).
public actor DiskCache {
    /// The pictures' folder.
    public static var defaultDirectory: URL { directory("images") }

    public static func directory(_ name: String) -> URL {
        URL.cachesDirectory.appending(path: KinofinInfo.bundleIdentifier).appending(path: name)
    }

    private let directory: URL
    private let byteLimit: Int
    /// Nil until the first scan ends: nothing is evicted before then, and reads never wait on the count.
    private var total: Int?
    private let counting: Task<Int, Never>

    public init(directory: URL = DiskCache.defaultDirectory, byteLimit: Int = 1_000_000_000) {
        self.directory = directory
        self.byteLimit = byteLimit
        counting = Task.detached(priority: .utility) { Self.scan(directory).reduce(0) { $0 + $1.size } }
        Task { await self.countFilesOnDisk() }
    }

    func countFilesOnDisk() async {
        let scanned = await counting.value
        guard total == nil else { return }
        total = scanned
        if scanned > byteLimit { evict() }
    }

    /// A file by its name: a picture's is `ImageRef.cacheName`, or the phone's own, which it knows by address. Not in turn
    /// with the rest: past the limit the oldest files are cleared, and every picture waited until they were.
    public nonisolated func data(named name: String) async -> Data? { file(named: name) }

    /// The same without the wait, for a small picture that has to be in the first frame.
    public nonisolated func file(named name: String) -> Data? {
        try? Data(contentsOf: directory.appending(path: name))
    }

    public func store(_ data: Data, named name: String) {
        let url = directory.appending(path: name)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // A page is written each time it is opened: counted as one more, it filled the cache with itself.
        let replaced = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard (try? data.write(to: url, options: .atomic)) != nil, let before = total else { return }
        total = before + data.count - replaced
        if total! > byteLimit { evict() }
    }

    /// Bytes the cache holds, for Settings › General › Artwork cache.
    public func byteCount() async -> Int {
        if let total { return total }
        return await counting.value
    }

    public func removeAll() {
        try? FileManager.default.removeItem(at: directory)
        total = 0
    }

    /// Every file whose name begins so.
    public func remove(prefix: String) {
        for file in Self.scan(directory) where file.url.lastPathComponent.hasPrefix(prefix) {
            guard (try? FileManager.default.removeItem(at: file.url)) != nil, let before = total else { continue }
            total = before - file.size
        }
    }

    private static func scan(_ directory: URL) -> [(url: URL, date: Date, size: Int)] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let urls =
            (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                let date = values.contentModificationDate, let size = values.fileSize
            else { return nil }
            return (url, date, size)
        }
    }

    /// Deletes the oldest files until a little under the limit, so the next store does not scan again.
    private func evict() {
        var files = Self.scan(directory)
        var remaining = files.reduce(0) { $0 + $1.size }
        let target = byteLimit * 95 / 100
        files.sort { $0.date < $1.date }
        for file in files where remaining > target {
            try? FileManager.default.removeItem(at: file.url)
            remaining -= file.size
        }
        total = remaining
    }
}

/// What the pictures' cache was called while pictures were all it held.
public typealias DiskImageCache = DiskCache
