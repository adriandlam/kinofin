import CoreGraphics
import Foundation
import KinofinKit

/// Bitmaps made once per subtitle, not on every tick of the clock.
public final class PGSImageCache {
    private var made: [String: CGImage] = [:]

    public init() {}

    public func image(set: Int, index: Int, _ image: PGSImage) -> CGImage? {
        let key = "\(set)-\(index)"
        if let picture = made[key] { return picture }
        guard let provider = CGDataProvider(data: Data(image.rgba) as CFData),
            let picture = CGImage(
                width: image.width, height: image.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: image.width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        if made.count > 64 { made.removeAll() }
        made[key] = picture
        return picture
    }
}

extension PGSDisplaySet {
    /// Where `image` goes, as mpv places it, so a track looks the same in either player. `shown` is the part of the picture
    /// on screen; `height` is the picture's when it is fitted: Fill Screen moves a line and never enlarges it. `lift` is for
    /// the lines at the bottom, and leaves a sign above them where it is.
    public func frame(of image: PGSImage, on shown: CGRect, fitted height: CGFloat, lift: CGFloat = 0) -> CGRect {
        let place = shown.height / CGFloat(screenHeight)
        let scale = height / CGFloat(screenHeight)
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        let x = shown.midX + (CGFloat(image.x) + CGFloat(image.width) / 2 - CGFloat(screenWidth) / 2) * place
        let y = shown.minY + (CGFloat(image.y) + CGFloat(image.height) / 2) * place - size.height / 2
        let lifted = image.y * 2 < screenHeight ? y : max(y - lift, shown.minY)
        return CGRect(origin: CGPoint(x: x - size.width / 2, y: lifted), size: size)
    }
}
