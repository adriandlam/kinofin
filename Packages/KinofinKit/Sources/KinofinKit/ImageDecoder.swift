// Adapted from Loupe, the maintainer's own earlier app.
import CoreGraphics
import Foundation
import ImageIO

public enum ImageDecoder {
    /// Hotel Wi-Fi or a proxy can answer a picture's address with a web page and status 200.
    static func isPicture(_ data: Data) -> Bool {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap(CGImageSourceGetType) != nil
    }

    /// Decodes in one ImageIO call, no larger than `maxPixel` on the long side, then redraws in the display's colour
    /// space so Core Animation doesn't convert it on the main thread.
    @concurrent public static func decode(_ data: Data, maxPixel: Int) async -> CGImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
            let image = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: max(maxPixel, 1),
                ] as CFDictionary)
        else { return nil }
        return readyForDisplay(image)
    }

    /// Opened and not decoded, for a picture of which only parts are looked at: it holds its file, and no pixels.
    @concurrent public static func open(_ data: Data) async -> CGImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        return CGImageSourceCreateWithData(data as CFData, options)
            .flatMap { CGImageSourceCreateImageAtIndex($0, 0, options) }
    }

    /// One part of an opened picture, decoded by itself. The first one takes ImageIO through the whole file: it notes
    /// where each part begins, and the next ones take a fraction of a millisecond.
    @concurrent public static func decode(_ part: CGRect, of picture: CGImage) async -> CGImage? {
        picture.cropping(to: part).map(readyForDisplay)
    }

    #if os(macOS)
    // ponytail: the main display's, read once; on another display Core Animation converts again.
    private static let displaySpace = CGDisplayCopyColorSpace(CGMainDisplayID())
    #elseif os(iOS)
    private static let displaySpace = CGColorSpace(name: CGColorSpace.sRGB)!
    #endif

    private static func readyForDisplay(_ image: CGImage) -> CGImage {
        let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let alpha: CGImageAlphaInfo = opaque ? .noneSkipFirst : .premultipliedFirst
        guard
            let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: displaySpace, bitmapInfo: alpha.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return image }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage() ?? image
    }
}
