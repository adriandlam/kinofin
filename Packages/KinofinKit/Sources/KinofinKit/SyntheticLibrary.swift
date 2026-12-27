import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import UniformTypeIdentifiers

/// `count` invented movies served from memory, posters included, for measuring the grid without a server
/// (`-KinofinLibrary synthetic:<count>`). Nothing here reaches the network.
public struct SyntheticLibrary: Sendable {
    public static let account = Account(
        serverID: "synthetic", serverName: "Synthetic", baseURL: URL(string: "https://synthetic.invalid")!,
        userID: "synthetic-user", userName: "Synthetic", primaryImageTag: nil)

    public let movies: [BaseItem]
    public let transport: SyntheticTransport

    public init(count: Int) {
        let start = Date(timeIntervalSince1970: 1_796_000_000)
        movies = (0..<count).map { n in
            var m = BaseItem(id: String(format: "syn%06d", n), name: "Synthetic \(n + 1)", serverID: Self.account.serverID, type: .movie)
            m.productionYear = 1960 + n % 66
            m.providerIDs = ["Tmdb": String(900_000 + n)]
            m.imageTags = ["Primary": "p\(n)"]
            m.backdropImageTags = ["b\(n)"]
            m.runTimeTicks = Int64(80 + n % 90) * 600_000_000
            m.dateCreated = start.addingTimeInterval(-Double(n) * 600)
            return m
        }
        transport = SyntheticTransport(movies: movies)
    }
}

/// Answers the calls Home and the grids make, from `movies`; every image is a solid colour picked from its item.
public final class SyntheticTransport: HTTPTransport, Sendable {
    private let movies: [BaseItem]
    private let posters = Mutex<[String: Data]>([:])

    init(movies: [BaseItem]) {
        self.movies = movies
    }

    private struct Page: Encodable {
        let items: [BaseItem]
        let total: Int
        enum CodingKeys: String, CodingKey { case items = "Items", total = "TotalRecordCount" }
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let path = url.path()
        let query = Dictionary(
            (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") },
            uniquingKeysWith: { a, _ in a })
        func reply(_ status: Int, _ data: Data) -> (Data, HTTPURLResponse) {
            (data, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        func page(_ items: [BaseItem], total: Int) throws -> (Data, HTTPURLResponse) {
            reply(200, try JellyfinJSON.encoder.encode(Page(items: items, total: total)))
        }
        if path.contains("/Images/") {
            let id = path.split(separator: "/")[1]
            let wide = path.hasSuffix("/Backdrop")
            let key = "\(id)\(wide)"
            if let cached = posters.withLock({ $0[key] }) { return reply(200, cached) }
            let data = Self.png(seed: String(id), width: wide ? 640 : 200, height: wide ? 360 : 300)
            posters.withLock { $0[key] = data }
            return reply(200, data)
        }
        switch path {
        case "/System/Info/Public":
            // What `ServerHealth` asks: unanswered, the invented server read as down.
            let account = SyntheticLibrary.account
            return reply(200, try JSONEncoder().encode(PublicSystemInfo(id: account.serverID, serverName: account.serverName, version: "10.11.0")))
        case "/UserViews":
            var view = BaseItem(id: "synthetic-movies", name: "Movies", serverID: SyntheticLibrary.account.serverID, type: .collectionFolder)
            view.collectionType = .movies
            return try page([view], total: 1)
        case "/Items":
            guard query["includeItemTypes"] == ItemKind.movie.rawValue else { return try page([], total: 0) }
            let start = Int(query["startIndex"] ?? "0") ?? 0, limit = Int(query["limit"] ?? "200") ?? 200
            return try page(Array(movies.dropFirst(start).prefix(limit)), total: movies.count)
        case "/Items/Latest":
            return reply(200, try JellyfinJSON.encoder.encode(query["parentId"] == "synthetic-movies" ? Array(movies.prefix(20)) : []))
        case "/UserItems/Resume", "/Shows/NextUp":
            return try page([], total: 0)
        default:
            return reply(404, Data())
        }
    }

    static func png(seed: String, width: Int, height: Int) -> Data {
        let hue = CGFloat(seed.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 360 }) / 360
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: hsb(hue))!)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    /// A muted colour at `hue`, as RGBA.
    private static func hsb(_ hue: CGFloat) -> [CGFloat] {
        let (s, v) = (0.45, 0.45)
        let i = Int(hue * 6) % 6, f = hue * 6 - CGFloat(Int(hue * 6))
        let (p, q, t) = (v * (1 - s), v * (1 - f * s), v * (1 - (1 - f) * s))
        let rgb: (CGFloat, CGFloat, CGFloat) = [(v, t, p), (q, v, p), (p, v, t), (p, q, v), (t, p, v), (v, p, q)][i]
        return [rgb.0, rgb.1, rgb.2, 1]
    }
}

/// Tokens held in memory only: the synthetic library's sign-in never touches the login keychain.
public final class MemoryKeychain: KeychainAccess, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]

    public init() {}

    public func read(service: String, account: String) -> Result<Data, KeychainError> {
        lock.withLock { items["\(service)/\(account)"].map { .success($0) } ?? .failure(.notFound) }
    }

    public func add(service: String, account: String, data: Data) -> Bool {
        lock.withLock { items["\(service)/\(account)"] = data }
        return true
    }

    public func delete(service: String, account: String) {
        lock.withLock { items["\(service)/\(account)"] = nil }
    }

    public func deleteAll(service: String) {
        lock.withLock { items = items.filter { !$0.key.hasPrefix("\(service)/") } }
    }
}
