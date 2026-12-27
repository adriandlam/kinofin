import Foundation

/// One picture of subtitles on screen from `start` to `end` (nil: until the stream ends), in the video's own
/// coordinates (`screenWidth` × `screenHeight`).
public struct PGSDisplaySet: Equatable, Sendable {
    public let start: Double
    public var end: Double?
    public let screenWidth: Int
    public let screenHeight: Int
    public let images: [PGSImage]

    public init(start: Double, end: Double?, screenWidth: Int, screenHeight: Int, images: [PGSImage]) {
        (self.start, self.end, self.screenWidth, self.screenHeight, self.images) = (start, end, screenWidth, screenHeight, images)
    }
}

/// A subtitle bitmap. Kept run-length coded until it's shown: a film's worth decoded up front ran to gigabytes.
public struct PGSImage: Equatable, Sendable {
    public let x, y, width, height: Int
    private let source: Source

    enum Source: Equatable, Sendable {
        case decoded([UInt8])
        /// The object's run-length data, `palette` as 256 RGBA entries, and the part of the object shown.
        case coded(rle: [UInt8], palette: [UInt8], objectWidth: Int, objectHeight: Int, crop: Crop?)
    }

    struct Crop: Equatable, Sendable {
        let x, y: Int
    }

    public init(x: Int, y: Int, width: Int, height: Int, rgba: [UInt8]) {
        (self.x, self.y, self.width, self.height, source) = (x, y, width, height, .decoded(rgba))
    }

    init(x: Int, y: Int, width: Int, height: Int, source: Source) {
        (self.x, self.y, self.width, self.height, self.source) = (x, y, width, height, source)
    }

    /// Straight (not premultiplied) RGBA, rows top to bottom, decoded on each call: the overlay keeps what it draws.
    public var rgba: [UInt8] {
        switch source {
        case .decoded(let rgba): return rgba
        case .coded(let rle, let palette, let objectWidth, let objectHeight, let crop):
            let indices = PGS.decodeRLE(rle, width: objectWidth, height: objectHeight)
            let (cx, cy) = (crop?.x ?? 0, crop?.y ?? 0)
            var rgba = [UInt8](repeating: 0, count: width * height * 4)
            for row in 0..<height {
                for column in 0..<width {
                    let colour = Int(indices[(row + cy) * objectWidth + column + cx]) * 4
                    let at = (row * width + column) * 4
                    rgba[at] = palette[colour]
                    rgba[at + 1] = palette[colour + 1]
                    rgba[at + 2] = palette[colour + 2]
                    rgba[at + 3] = palette[colour + 3]
                }
            }
            return rgba
        }
    }

    /// The bytes this image holds while not shown.
    public var storedBytes: Int {
        switch source {
        case .decoded(let rgba): rgba.count
        case .coded(let rle, let palette, _, _, _): rle.count + palette.count
        }
    }
}

/// Blu-ray image subtitles (`.sup`): presentation (0x16), window (0x17), palette (0x14) and object (0x15) segments,
/// each set closed by an end segment (0x80). AVPlayer can't show them, and burning them in would re-encode 4K HDR
/// video, so the app decodes them and draws them itself.
public enum PGS {
    public enum ParseError: Error { case badMagic, truncated }

    private struct Composition {
        let object: Int
        let x, y: Int
        let crop: (x: Int, y: Int, w: Int, h: Int)?
    }

    public static func parse(_ data: Data) throws -> [PGSDisplaySet] {
        let bytes = [UInt8](data)
        var sets: [PGSDisplaySet] = []
        var palettes: [Int: [UInt8: [UInt8]]] = [:]
        // Objects persist across sets within an epoch; one may arrive in several segments.
        var objects: [Int: (width: Int, height: Int, rle: [UInt8])] = [:]
        var pending: (start: Double, width: Int, height: Int, palette: Int, compositions: [Composition])?
        var i = 0
        func u16(_ at: Int) -> Int { Int(bytes[at]) << 8 | Int(bytes[at + 1]) }

        guard !bytes.isEmpty else { return [] }
        while i < bytes.count {
            guard i + 13 <= bytes.count else { throw ParseError.truncated }
            guard bytes[i] == 0x50, bytes[i + 1] == 0x47 else { throw ParseError.badMagic }
            let pts = Double(Int(bytes[i + 2]) << 24 | Int(bytes[i + 3]) << 16 | Int(bytes[i + 4]) << 8 | Int(bytes[i + 5])) / 90_000
            let type = bytes[i + 10]
            let size = u16(i + 11)
            let p = i + 13
            guard p + size <= bytes.count else { throw ParseError.truncated }
            switch type {
            case 0x16 where size >= 11:
                let count = Int(bytes[p + 10])
                var compositions: [Composition] = []
                var c = p + 11
                for _ in 0..<count where c + 8 <= p + size {
                    let cropped = bytes[c + 3] & 0x80 != 0
                    let crop = cropped && c + 16 <= p + size ? (u16(c + 8), u16(c + 10), u16(c + 12), u16(c + 14)) : nil
                    compositions.append(Composition(object: u16(c), x: u16(c + 4), y: u16(c + 6), crop: crop))
                    c += cropped ? 16 : 8
                }
                if bytes[p + 7] & 0x80 != 0 { objects.removeAll() }  // epoch start: a fresh screen
                pending = (pts, u16(p), u16(p + 2), Int(bytes[p + 9]), compositions)
            case 0x14 where size >= 2:
                var entries = palettes[Int(bytes[p])] ?? [:]
                var e = p + 2
                while e + 5 <= p + size {
                    entries[bytes[e]] = rgba(y: bytes[e + 1], cr: bytes[e + 2], cb: bytes[e + 3], alpha: bytes[e + 4])
                    e += 5
                }
                palettes[Int(bytes[p])] = entries
            case 0x15 where size >= 4:
                let id = u16(p)
                if bytes[p + 3] & 0x80 != 0, size >= 11 {
                    objects[id] = (u16(p + 7), u16(p + 9), Array(bytes[(p + 11)..<(p + size)]))
                } else if var object = objects[id] {
                    object.rle += bytes[(p + 4)..<(p + size)]
                    objects[id] = object
                }
            case 0x80:
                if let set = pending {
                    if !sets.isEmpty, sets[sets.count - 1].end == nil { sets[sets.count - 1].end = set.start }
                    // 256 RGBA entries; an index the palette doesn't define is clear.
                    var palette = [UInt8](repeating: 0, count: 256 * 4)
                    for (index, colour) in palettes[set.palette] ?? [:] {
                        palette.replaceSubrange((Int(index) * 4)..<(Int(index) * 4 + 4), with: colour)
                    }
                    // The format allows two objects a screen, each within the frame; anything bigger is corrupt or hostile
                    // and would allocate gigabytes.
                    let frame = (width: min(set.width, 4096), height: min(set.height, 4096))
                    let images = set.compositions.prefix(2).compactMap { c -> PGSImage? in
                        guard let object = objects[c.object], object.width > 0, object.height > 0,
                            object.width <= frame.width, object.height <= frame.height
                        else { return nil }
                        // The shown part: the whole object, or its crop when that lies within it.
                        var (width, height, crop) = (object.width, object.height, PGSImage.Crop?.none)
                        if let c = c.crop {
                            let w = min(c.w, object.width - c.x), h = min(c.h, object.height - c.y)
                            if w > 0, h > 0, c.x >= 0, c.y >= 0 { (width, height, crop) = (w, h, PGSImage.Crop(x: c.x, y: c.y)) }
                        }
                        return PGSImage(
                            x: c.x, y: c.y, width: width, height: height,
                            source: .coded(rle: object.rle, palette: palette, objectWidth: object.width, objectHeight: object.height, crop: crop))
                    }
                    if !images.isEmpty {
                        sets.append(PGSDisplaySet(start: set.start, end: nil, screenWidth: set.width, screenHeight: set.height, images: images))
                    }
                    pending = nil
                }
            default: break
            }
            i = p + size
        }
        return sets
    }

    /// Palette indices, `width` × `height`, from run-length data: a non-zero byte is one pixel; zero starts a code:
    /// 00 ends the line, 00LLLLLL and 01LLLLLL LLLLLLLL are runs of colour 0, 10LLLLLL CC and 11LLLLLL LLLLLLLL CC
    /// runs of colour C.
    public static func decodeRLE(_ rle: [UInt8], width: Int, height: Int) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: width * height)
        var (x, y, i) = (0, 0, 0)
        func put(_ colour: UInt8, _ count: Int) {
            guard y < height else { return }
            let n = min(count, width - x)
            if n > 0 { pixels.replaceSubrange((y * width + x)..<(y * width + x + n), with: repeatElement(colour, count: n)) }
            x += max(n, 0)
        }
        while i < rle.count, y < height {
            let byte = rle[i]
            i += 1
            if byte != 0 {
                put(byte, 1)
                continue
            }
            guard i < rle.count else { break }
            let code = rle[i]
            i += 1
            if code == 0 {
                (x, y) = (0, y + 1)
                continue
            }
            let long = code & 0x40 != 0
            var length = Int(code & 0x3F)
            if long {
                guard i < rle.count else { break }
                length = length << 8 | Int(rle[i])
                i += 1
            }
            if code & 0x80 != 0 {
                guard i < rle.count else { break }
                put(rle[i], length)
                i += 1
            } else {
                put(0, length)
            }
        }
        return pixels
    }

    /// BT.709, limited range, as Blu-ray HD subtitles are mastered.
    static func rgba(y: UInt8, cr: UInt8, cb: UInt8, alpha: UInt8) -> [UInt8] {
        let l = (Double(y) - 16) * 255 / 219
        let r = (Double(cr) - 128) * 255 / 224, b = (Double(cb) - 128) * 255 / 224
        func clamp(_ v: Double) -> UInt8 { UInt8(min(max(v.rounded(), 0), 255)) }
        return [clamp(l + 1.5748 * r), clamp(l - 0.1873 * b - 0.4681 * r), clamp(l + 1.8556 * b), alpha]
    }
}
