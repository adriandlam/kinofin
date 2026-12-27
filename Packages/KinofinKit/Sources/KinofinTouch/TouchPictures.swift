#if os(iOS)
import Foundation
import KinofinKit
import KinofinModels
import SwiftUI

enum TouchArtwork: Sendable {
    case backdrop
    case poster(title: String, badged: Bool)
    case thumbnail(title: String)
    case logo(title: String)
    case still
}

/// Resolves artwork already available to a screen and loads the rest by request.
struct TouchImageSource: Sendable {
    var picture: @MainActor @Sendable (URLRequest?, TouchArtwork) -> AnyView? = { _, _ in nil }
    var data: @Sendable (URLRequest) async -> Data? = { await TouchPictures.data($0) }
    var downloadBackground: @MainActor @Sendable (String?) -> Color? = { _ in nil }
    var prefetch: @MainActor @Sendable ([URLRequest]) async -> Void = { await TouchPrefetch.shared.pictures($0) }
}

extension EnvironmentValues {
    @Entry var images = TouchImageSource()
}

/// Faces and Now Playing share the session and its redirect policy.
public enum TouchPictures {
    static let transport = URLSessionTransport()
    /// Artwork kept on disk between launches, as on the Mac; Settings › General shows its size and clears it.
    static let cache = DiskImageCache()

    static let loader = ImageLoader(cache: cache, memory: decoded, transport: transport, baseURL: { _ in nil })
    static let decoded = MemoryImageCache(costLimit: 64 * 1024 * 1024)
    /// The pages kept for reading with no server: counted and cleared with the artwork.
    public static let pages = PageStore()

    /// `HomeModel.awayAddresses`: those servers aren't asked for a picture.
    public static func setAway(_ addresses: Set<URL>) { loader.setAway(addresses) }

    /// The memory cache's key. Every picture's body builds it on every pass, so it is plain text: hashing it
    /// (JSON, SHA-256, hex) cost 29 µs a picture against 2 µs for this. The sign-in isn't in it, as in `name`: a server
    /// gets it a moment after Home shows, and every picture blanked and faded in again.
    static func decodedName(_ request: URLRequest, pixels: Int) -> String? {
        guard pixels > 0, let url = request.url?.absoluteString else { return nil }
        return "\(pixels)\n\(url)"
    }

    public static func removeAll() async {
        decoded.removeAll()
        await cache.removeAll()
        await pages.removeAll()
    }
    static func byteCount() async -> Int { await cache.byteCount() + pages.byteCount() }

    static func name(_ request: URLRequest) -> String? { ImageLoader.fileName(request) }

    /// A cover kept at a larger size than it is asked for now is used: after an update, or with smaller posters,
    /// nothing is fetched anew, nor grey with no server.
    static func artwork(_ request: URLRequest) -> ImageLoader.Artwork? {
        name(request).map {
            ImageLoader.Artwork(request: request, diskName: $0, larger: PictureSize.covers(request, larger: true).compactMap(name))
        }
    }

    /// The rows ahead. Not on the main actor: naming a picture's file takes some 30 µs, for each cover of each row
    /// passed.
    @concurrent static func prefetch(_ requests: [URLRequest]) async {
        await loader.prefetch(artwork: requests.compactMap(artwork))
    }

    /// A title opens with a decoded logo and a backdrop sized for the transition. The hero can refine the backdrop.
    static let openingBackdropPixels = 1024

    static func warm(_ request: URLRequest, pixels: Int) async {
        guard let asset = artwork(request), let key = decodedName(request, pixels: pixels),
            decoded.image(named: key) == nil else { return }
        await loader.prefetch(artwork: asset)
        guard !Task.isCancelled, let data = await cache.data(named: asset.diskName),
            let image = await ImageDecoder.decode(data, maxPixel: pixels), !Task.isCancelled else { return }
        decoded.insert(image, named: key)
    }

    /// Artwork views and prefetches share the same request, queue, and disk cache.
    static func data(_ request: URLRequest) async -> Data? {
        guard let artwork = artwork(request) else { return nil }
        return await loader.data(for: artwork)
    }

    /// A cover kept at a smaller size than it is asked for: it stands until that one comes.
    @concurrent static func smaller(_ request: URLRequest) async -> Data? {
        PictureSize.standIn(request) { name($0).flatMap(cache.file) }
    }

    /// For a picture its server didn't give: a cover kept smaller, or what a download kept of it, smaller too. So it
    /// only stands in until the server is back.
    @concurrent static func saved(_ request: URLRequest) async -> Data? {
        if let cover = await smaller(request) { return cover }
        return request.url.flatMap { DownloadStore().image(at: $0) }
    }

    /// What another screen has shown of a download's picture, at the width that one asks for: one added while its server
    /// is away has nothing kept beside it yet.
    @concurrent static func shown(_ ref: ImageRef) async -> Data? {
        // Its name on disk goes by the title and tag (`ImageLoader.fileName`), so any address does. Nothing is asked
        // there.
        let address = URL(string: "https://server")!
        for width in [360, 440, 600, 640, 800, 1600] where width >= ref.maxWidth {
            let picture = URLRequest(url: ref.at(width: width).url(baseURL: address))
            if let name = name(picture), let data = await cache.data(named: name) { return data }
        }
        return nil
    }
}
#endif
