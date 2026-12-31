import Foundation

/// What URLSession lets a download go on from. It names a partial file in tmp/ and says how many of its bytes count.
package enum DownloadPart {
    private static func read(_ part: Data) -> (file: String, bytes: Int64)? {
        guard
            let said = try? NSKeyedUnarchiver(forReadingFrom: part).decodeObject(
                of: [NSDictionary.self, NSString.self, NSData.self, NSNumber.self],
                forKey: "NSKeyedArchiveRootObjectKey") as? NSDictionary,
            let file = said["NSURLSessionResumeInfoTempFileName"] as? String,
            let bytes = said["NSURLSessionResumeBytesReceived"] as? Int64
        else { return nil }
        return (file, bytes)
    }

    package static func isReadable(_ part: Data) -> Bool { read(part) != nil }

    /// How much of the file is here with it.
    package static func bytes(_ part: Data?) -> Int64 { part.flatMap(read)?.bytes ?? 0 }

    /// The app's own transfer writes on into the file its part names. After a crash the file is longer than the part
    /// says, and URLSession would append to its end and call the whole a success (measured): what is too much is cut
    /// off. False when nothing can go on from it.
    package static func cutBack(_ part: Data, in folder: URL = FileManager.default.temporaryDirectory) -> Bool {
        guard let (file, bytes) = read(part) else { return false }
        let path = folder.appending(path: file).path
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value ?? 0
        guard size >= bytes else { return false }
        return size == bytes || truncate(path, off_t(bytes)) == 0
    }

    /// Once a transfer is cut, the system may clear its file when room is short, and all of the film is asked for again: until
    /// the next one brings its first bytes the file is marked for that. A clone in its place isn't, and takes no room
    /// (measured on a Mac: 0.3 milliseconds).
    package static func hold(_ part: Data, in folder: URL = FileManager.default.temporaryDirectory) {
        guard let name = read(part)?.file else { return }
        let file = folder.appending(path: name).path
        let clone = file + ".clone"
        // Not FileManager's copy: where that can't clone, it copies all of the film.
        guard clonefile(file, clone, 0) == 0 else { return }
        if rename(clone, file) != 0 { unlink(clone) }
    }

    /// Cancels a transfer and hands over its part, the file held by then: the main actor can come to it seconds late,
    /// and all that had arrived could be cleared meanwhile.
    package static func cut(_ transfer: URLSessionDownloadTask, then: @escaping @Sendable (Data?) -> Void) {
        transfer.cancel { part in
            if let part { hold(part) }
            then(part)
        }
    }

    /// Whether cancelling a transfer leaves a part, by what Apple asks for: its server sends pieces of a file, and says
    /// when that has changed.
    package static func isLeft(by transfer: URLSessionTask) -> Bool {
        guard let answer = transfer.response as? HTTPURLResponse else { return false }
        return (answer.statusCode == 206 || answer.value(forHTTPHeaderField: "Accept-Ranges") == "bytes")
            && ["ETag", "Last-Modified"].contains { answer.value(forHTTPHeaderField: $0) != nil }
    }

    /// The partial files of an app that was killed: nothing else deletes them, and one can be as large as a film. Only
    /// what is from before `launch` and in no part of what is `unfinished`.
    package static func removeLeftovers(
        of unfinished: [(manifest: DownloadManifest, part: Data?)], before launch: Date,
        in folder: URL = FileManager.default.temporaryDirectory
    ) {
        // One that should have a part and gives none can't be read yet, as before the phone is first unlocked. A
        // smaller copy has none: paused, it kept a killed app's film here.
        guard
            unfinished.allSatisfy({
                $0.part != nil || $0.manifest.convertedBitrate != nil || $0.manifest.receivedBytes ?? 0 == 0
            })
        else { return }
        let parts = unfinished.compactMap(\.part)
        let kept = parts.compactMap { read($0)?.file }
        guard kept.count == parts.count else { return }
        let files = FileManager.default
        for name in (try? files.contentsOfDirectory(atPath: folder.path)) ?? []
        where name.hasPrefix("CFNetworkDownload_") && !kept.contains(name) {
            let path = folder.appending(path: name).path
            guard let last = try? files.attributesOfItem(atPath: path)[.modificationDate] as? Date, last < launch
            else { continue }
            try? files.removeItem(atPath: path)
        }
    }
}
