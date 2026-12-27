// Adapted from Loupe, the maintainer's own earlier app.
import CoreGraphics
import Foundation

public final class MemoryImageCache: Sendable {
    public static var defaultCostLimit: Int {
        min(max(Int(ProcessInfo.processInfo.physicalMemory / 32), 256_000_000), 512_000_000)
    }

    // NSCache is thread-safe; it is not marked Sendable.
    private nonisolated(unsafe) let cache = NSCache<NSString, CGImage>()

    public init(costLimit: Int = MemoryImageCache.defaultCostLimit) {
        cache.totalCostLimit = costLimit
    }

    public func image(for ref: ImageRef) -> CGImage? { image(named: ref.cacheName) }

    public func image(named key: String) -> CGImage? { cache.object(forKey: key as NSString) }

    public func insert(_ image: CGImage, for ref: ImageRef) {
        insert(image, named: ref.cacheName)
    }

    public func insert(_ image: CGImage, named key: String) {
        cache.setObject(image, forKey: key as NSString, cost: image.bytesPerRow * image.height)
    }

    public func removeAll() { cache.removeAllObjects() }
}
