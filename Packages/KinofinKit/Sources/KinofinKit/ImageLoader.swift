import CoreGraphics
import CryptoKit
import Foundation
import Synchronization

/// Memory, then disk, then the server; one request per image however many views ask at once, and only
/// `downloadsAtOnce` downloads at a time, but for a server that would wait behind another (`hasSlot`), the newest asked
/// first. What is fetched for later (`prefetch`) goes behind everything a view is waiting for.
public actor ImageLoader {
    /// A grid asking for hundreds at once timed them all out together, and the server's other calls with them.
    public static let downloadsAtOnce = 6
    /// The most that waits for later: a fling down a long grid leaves rows behind it, and past this many the oldest
    /// asked for is let go rather than fetched for nobody.
    public static let laterAtOnce = 80

    /// The file the phone keeps a picture under: its address, hashed (the token goes in a header, never in the name). A
    /// tagged one goes by its title and tag alone: a server has another address away from home, where what was seen at
    /// home was gone.
    public static func fileName(_ request: URLRequest) -> String? {
        guard var url = request.url?.absoluteString else { return nil }
        if url.contains("tag="), let path = url.range(of: "/Items/") { url = String(url[path.lowerBound...]) }
        return SHA256.hash(data: Data(url.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The phone already has an authenticated request and decodes to the view's actual size.
    public struct Artwork: Hashable, Sendable {
        public let request: URLRequest
        public let diskName: String
        /// The files of the same picture at larger sizes: one that is here already is used, and nothing asked for.
        let larger: [String]
        private let headers: [String: String]

        public init(request: URLRequest, diskName: String, larger: [String] = []) {
            var request = request
            // Jellyfin shows pictures to anybody, and the Mac asks without the sign-in. Over plain http it stays out
            // here too: another machine may have the server's address by now.
            if request.url?.scheme != "https" { request.setValue(nil, forHTTPHeaderField: "Authorization") }
            self.request = request
            self.diskName = diskName
            self.larger = larger
            headers = request.allHTTPHeaderFields ?? [:]
        }
    }

    private enum Asset: Hashable, Sendable {
        case image(ImageRef)
        case artwork(Artwork)

        /// A title's cover, an episode's frame or an actor's face: small, and many on a page.
        var isCover: Bool {
            switch self {
            case .image(let ref): ref.kind == .primary
            case .artwork(let artwork): artwork.request.url?.lastPathComponent == ImageKind.primary.rawValue
            }
        }
    }

    private enum Loaded: Sendable {
        case image(CGImage)
        case data(Data)
    }

    private struct Entry {
        let id: UUID
        let task: Task<Loaded?, Never>
        var waiters: Int
        /// Asked for only for later, so far: it waits behind every view's and can be let go. A view asking ends that,
        /// wherever the load has got to.
        var later = false
        /// Asked for ahead by `prefetch`, which doesn't wait for it.
        var ahead = false
        /// When it was asked for, among what is for later: the nearest row is named first.
        var asked = 0
    }

    private let disk: DiskImageCache
    public nonisolated let memory: MemoryImageCache
    private let transport: any HTTPTransport
    private let baseURL: @Sendable (String) -> URL?
    /// Pictures kept beside downloads: read when the cache has let one go, before the server is asked.
    private let saved: @Sendable (ImageRef) -> Data?
    /// The addresses of servers known to be away.
    private let away = Mutex<Set<URL>>([])
    private var inFlight: [Asset: Entry] = [:]
    /// By the address asked (`RedirectPolicy.origin`). One with nothing on its way has no entry.
    private var downloading: [String: Int] = [:]
    /// Loads waiting for a download slot; the last is served first, so what's for later goes in at the front, the
    /// first asked for nearest the views'.
    private var queue: [(ref: Asset, server: String, later: Bool, asked: Int, go: CheckedContinuation<Bool, Never>)] =
        []
    private var asked = 0

    /// The widths the Mac's grids ask for a picture at (`PosterTile.gridPixels`).
    private static let gridWidths = [320, 400, 600]

    /// The waits before a failed download is tried again: a busy server or a dropped connection, not a 404.
    private let retryAfter: [Duration]

    /// `baseURL` answers a server ID with its address; nil means the server is unknown and nothing loads.
    public init(
        cache: DiskImageCache, memory: MemoryImageCache = MemoryImageCache(), transport: any HTTPTransport,
        baseURL: @escaping @Sendable (String) -> URL?, retryAfter: [Duration] = [.milliseconds(400), .milliseconds(1500)],
        saved: @escaping @Sendable (ImageRef) -> Data? = { _ in nil }
    ) {
        self.saved = saved
        self.retryAfter = retryAfter
        disk = cache
        self.memory = memory
        self.transport = transport
        self.baseURL = baseURL
    }

    /// The servers known to be away, by address: what is on disk shows, and they are asked nothing until they are back.
    /// A page waited out each of their pictures before it drew the one saved beside a download.
    public nonisolated func setAway(_ addresses: Set<URL>) { away.withLock { $0 = addresses } }

    private func isAway(_ request: URLRequest) -> Bool {
        let address = request.url?.absoluteString ?? ""
        // To the path pictures are asked at: one server can live in a folder of another's address.
        return away.withLock { away in
            away.contains { base in ["/Items/", "/UserImage"].contains { address.hasPrefix(base.absoluteString + $0) } }
        }
    }

    /// Fetched for later (the rows about to scroll in, the page about to open), nearest first: into memory and onto
    /// disk, behind everything a view is waiting for. Let go when a view has taken it up and left before its download
    /// began: the rest of what a fling flew past was fetched for nobody.
    public func prefetch(_ refs: [ImageRef]) {
        enqueue(refs.filter { memory.image(for: $0) == nil }.map(Asset.image))
    }

    public func prefetch(artwork: [Artwork]) {
        enqueue(artwork.map(Asset.artwork))
    }

    /// Speculative artwork tied to a title's lifetime. A visible request can take over the same download.
    public func prefetch(artwork: Artwork) async {
        guard !Task.isCancelled else { return }
        _ = await wait(for: .artwork(artwork), later: true)
    }

    private func enqueue(_ assets: [Asset]) {
        for asset in assets where inFlight[asset] == nil {
            inFlight[asset] = start(asset, later: true, ahead: true)
        }
    }

    private func start(_ asset: Asset, later: Bool, ahead: Bool = false) -> Entry {
        let id = UUID()
        asked += 1
        return Entry(id: id, task: Task(priority: later ? .utility : nil) { await self.load(asset, id) },
            waiters: 0, later: later, ahead: ahead, asked: asked)
    }

    public func image(_ ref: ImageRef) async -> CGImage? {
        if let hit = memory.image(for: ref) { return hit }
        guard case .image(let image) = await wait(for: .image(ref)) else { return nil }
        return image
    }

    /// What a grid's poster stands on until its own size is in, as on the iPhone (`PictureSize.standIn`): the nearest
    /// smaller one kept. None once its own is here too: that comes as fast. And none at a width no grid asks for, or a
    /// home video's page would open on a blur of its tile.
    public func smaller(_ ref: ImageRef) async -> (ref: ImageRef, image: CGImage)? {
        guard Self.gridWidths.contains(ref.maxWidth) else { return nil }
        for width in Self.gridWidths.reversed() where width < ref.maxWidth {
            let smaller = ref.at(width: width)
            guard let data = await kept(smaller.cacheName), await kept(ref.cacheName) == nil,
                let image = await ImageDecoder.decode(data, maxPixel: width * 2)
            else { continue }
            return (smaller, image)
        }
        return nil
    }

    public func data(for artwork: Artwork) async -> Data? {
        guard case .data(let data) = await wait(for: .artwork(artwork)) else { return nil }
        return data
    }

    private func wait(for ref: Asset, later: Bool = false) async -> Loaded? {
        var entry = inFlight[ref] ?? start(ref, later: later)
        entry.waiters += 1
        if !later {
            entry.later = false
            // A visible picture goes ahead of speculative work, even if it was already queued.
            if let at = queue.firstIndex(where: { $0.ref == ref && $0.later }) {
                var waiting = queue.remove(at: at)
                waiting.later = false
                queue.append(waiting)
            }
        }
        inFlight[ref] = entry
        let (task, id) = (entry.task, entry.id)
        // A view that goes (a tile scrolled away) stops waiting.
        return await withTaskCancellationHandler { await task.value } onCancel: { Task { await self.abandon(ref, id) } }
    }

    private func abandon(_ ref: Asset, _ id: UUID) {
        guard var entry = inFlight[ref], entry.id == id else { return }
        entry.waiters -= 1
        inFlight[ref] = entry
        guard !isWanted(ref, id) else { return }
        if let at = queue.firstIndex(where: { $0.ref == ref }) {
            letGo(at)
        } else if !entry.ahead, !ref.isCover {
            // A row's downloads are let finish, six at the most: cut short, each takes its connection with it, and a
            // fling would do that for every row. A page's backdrop is large, and would hold up the next page's.
            entry.task.cancel()
            inFlight[ref] = nil
        }
    }

    /// Out of the queue without a slot. A view that asks from here on starts a load of its own.
    private func letGo(_ at: Int) {
        let waiting = queue.remove(at: at)
        inFlight[waiting.ref] = nil
        waiting.go.resume(returning: false)
    }

    /// Whether anybody still has a use for this load: a view, or a row that is yet to come.
    private func isWanted(_ ref: Asset, _ id: UUID) -> Bool {
        guard let entry = inFlight[ref], entry.id == id else { return false }
        return entry.waiters > 0 || (entry.ahead && entry.later)
    }

    /// Whether one more may go to `server`. Six over all: with more, the first of them comes late on a slow line. But a
    /// server that is asleep keeps each of its slots for ten seconds, and the others' covers waited behind it for up to
    /// two minutes. So one that has nothing on its way may always be asked for one, for later too.
    private func hasSlot(_ server: String) -> Bool {
        downloading[server] == nil || downloading.values.reduce(0, +) < Self.downloadsAtOnce
    }

    /// A download slot; false if nobody wants the load any more, its server is known to be away, or it was let go while
    /// it waited.
    private func slot(_ ref: Asset, _ id: UUID, for request: URLRequest, at server: String) async -> Bool {
        guard !isAway(request), isWanted(ref, id), let entry = inFlight[ref] else { return false }
        let (later, asked) = (entry.later, entry.asked)
        if hasSlot(server) {
            downloading[server, default: 0] += 1
            return true
        }
        let granted = await withCheckedContinuation { (go: CheckedContinuation<Bool, Never>) in
            if later {
                // Behind the views' and behind what was asked for later before it: the nearest rows come first. By
                // when each was asked for, not when its load got here: each reads the disk first, and two loads
                // started together arrive in either order.
                let place = queue.firstIndex { !$0.later || $0.asked < asked } ?? queue.count
                queue.insert((ref, server, true, asked, go), at: place)
                if queue.count(where: \.later) > Self.laterAtOnce, let oldest = queue.lastIndex(where: \.later) {
                    letGo(oldest)
                }
            } else {
                queue.append((ref, server, false, 0, go))
            }
        }
        guard granted else { return false }
        // `free` handed this load its slot. Its server may have been found to be away while it waited.
        if !isWanted(ref, id) || isAway(request) {
            free(server)
            return false
        }
        return true
    }

    /// Downloads a view is waiting for that are waiting for a slot. For tests: a load reaches the queue a few hops
    /// after it is asked for, and a test that frees the slots before then is timing the hops.
    var viewsWaiting: Int { queue.count { !$0.later } }
    /// Loads that aren't done, waiting ones included. For tests, for the same reason.
    var loading: Int { inFlight.count }

    /// Hands the slot to the last in line whose server may be asked. Beyond that, what a view is waiting for goes until
    /// its server has its even share of the six, whatever the others hold: one at a time is slow from far away.
    private func free(_ server: String) {
        downloading[server] = downloading[server].flatMap { $0 > 1 ? $0 - 1 : nil }
        while let at = queue.lastIndex(where: {
            let own = downloading[$0.server, default: 0]
            return hasSlot($0.server) || !$0.later && own * downloading.count < Self.downloadsAtOnce
        }) {
            let waiting = queue.remove(at: at)
            downloading[waiting.server, default: 0] += 1
            waiting.go.resume(returning: true)
        }
    }

    /// The picture from the server. A failure that may pass (a busy server, a dropped connection, a timeout) is tried
    /// again after `retryAfter`'s waits, its slot given up meanwhile; a server's plain no (404) is not.
    private func download(_ ref: Asset, _ id: UUID, request: URLRequest, attempts: Int) async -> Data? {
        let server = request.url.flatMap(RedirectPolicy.origin) ?? ""
        for attempt in 0...attempts {
            guard await slot(ref, id, for: request, at: server) else { return nil }
            let answer = try? await transport.send(request)
            free(server)
            if let (body, response) = answer, ImageDecoder.isPicture(body) {
                switch ref {
                case .image where response.statusCode == 200: return body
                case .artwork where (200..<300).contains(response.statusCode): return body
                default: break
                }
            }
            if let status = answer?.1.statusCode, (400..<500).contains(status), !HTTPStatus.isTemporary(status) {
                return nil
            }
            guard attempt < attempts, !Task.isCancelled else { return nil }
            try? await Task.sleep(for: retryAfter[attempt])
            if Task.isCancelled { return nil }
        }
        return nil
    }

    /// The file on disk, unless it isn't a picture: one kept before that was checked is asked for again.
    private func kept(_ name: String) async -> Data? {
        await disk.data(named: name).flatMap { ImageDecoder.isPicture($0) ? $0 : nil }
    }

    private func load(_ asset: Asset, _ id: UUID) async -> Loaded? {
        defer { if inFlight[asset]?.id == id { inFlight[asset] = nil } }
        switch asset {
        case .image(let ref):
            var data = await kept(ref.cacheName)
            // One a grid has shown wider does as well, and nobody is asked: the grids had every poster at 400 before
            // most came at 320, and a download added while its server is away has nothing kept beside it yet.
            for width in Self.gridWidths where data == nil && width > ref.maxWidth {
                data = await kept(ref.at(width: width).cacheName)
            }
            if data == nil { data = saved(ref) }
            if data == nil, let base = baseURL(ref.serverID),
                let body = await download(asset, id, request: URLRequest(url: ref.url(baseURL: base)), attempts: retryAfter.count) {
                data = body
                await disk.store(body, named: ref.cacheName)
            }
            guard let data, isWanted(asset, id), let image = await ImageDecoder.decode(data, maxPixel: ref.maxWidth * 2) else { return nil }
            memory.insert(image, for: ref)
            return .image(image)
        case .artwork(let artwork):
            for name in [artwork.diskName] + artwork.larger {
                if let data = await kept(name) { return .data(data) }
            }
            // The phone's visible pictures already choose their own retry schedule.
            guard let data = await download(asset, id, request: artwork.request, attempts: 0) else { return nil }
            await disk.store(data, named: artwork.diskName)
            return .data(data)
        }
    }
}
