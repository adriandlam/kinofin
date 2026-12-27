import Foundation

public enum PictureSize {
    /// ImageIO takes the longest side. Reuse a decode across small layout changes.
    public static func bucket(longSide: Double, scale: Double) -> Int {
        let pixels = longSide * scale
        guard pixels.isFinite, pixels > 0 else { return 0 }
        return Int((min(pixels, 4096) / 128).rounded(.up)) * 128
    }

    /// The long side, in points, of a picture cut to a 16:9 box `width` wide. Where a still goes there may be a season's
    /// poster, half as high again as it is wide, or a frame as wide as a cinema's: decoded for the box's own long side,
    /// both were enlarged to fill it.
    public static func longSide(cutToWidth width: Double) -> Double { width * 1.5 }

    /// What the iPhone and iPad ask for covers at. No more steps than these: a server makes and keeps a file for every
    /// size it is asked for.
    public static let coverWidths = [360, 440, 600]

    /// A cover asked for at 600, at the smallest step that fills `pixels` on its long side, a poster being half as high
    /// again as it is wide. At 600 each weighed 162 KB and was decoded down to what 360 or 440 holds, 62 or 88 KB
    /// (measured, 2026-12-24). Any other picture as it came.
    public static func cover(_ request: URLRequest, pixels: Int) -> URLRequest {
        guard coverWidth(request) == 600, let width = coverWidths.first(where: { $0 * 3 >= pixels * 2 }) else { return request }
        return cover(request, from: 600, to: width)
    }

    /// The same cover at the steps above its own, or below it, the nearest first; none for any other picture.
    public static func covers(_ request: URLRequest, larger: Bool) -> [URLRequest] {
        guard let asked = coverWidth(request) else { return [] }
        let steps = larger ? coverWidths.filter { $0 > asked } : coverWidths.filter { $0 < asked }.reversed()
        return steps.map { cover(request, from: asked, to: $0) }
    }

    /// What a cover stands on until its own size is in: the nearest smaller one of those `kept`. Nil once its own, or a
    /// larger one that serves for it, is here too: that comes as fast.
    public static func standIn(_ request: URLRequest, kept: (URLRequest) -> Data?) -> Data? {
        for smaller in covers(request, larger: false) {
            guard let data = kept(smaller) else { continue }
            return ([request] + covers(request, larger: true)).contains { kept($0) != nil } ? nil : data
        }
        return nil
    }

    private static func coverWidth(_ request: URLRequest) -> Int? {
        guard let url = request.url?.absoluteString, url.contains("/Images/Primary?") else { return nil }
        return coverWidths.first { url.contains("maxWidth=\($0)&") }
    }

    private static func cover(_ request: URLRequest, from asked: Int, to width: Int) -> URLRequest {
        var request = request
        request.url = (request.url?.absoluteString.replacingOccurrences(of: "maxWidth=\(asked)&", with: "maxWidth=\(width)&"))
            .flatMap(URL.init(string:))
        return request
    }
}
