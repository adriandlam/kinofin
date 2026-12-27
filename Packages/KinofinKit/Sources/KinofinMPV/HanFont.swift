import CoreText
import Foundation
import KinofinKit
import KinofinModels
import Synchronization

/// The system's Chinese letters as a font file mpv can read. Apple keeps them (PingFang) in a format of its own, `hvgl`,
/// which FreeType reads from 2.15 on. MPVKit 1.1.1 has 2.14.3, and in styled subtitles every Chinese letter was a box
/// (2026-12-24, on the Mac and the phone). CoreText hands out the outlines, quadratic curves as TrueType has them.
// ponytail: goes when MPVKit brings FreeType 2.15 with its HVF driver; `systemLettersStillNeedAFile` says when.
enum HanFont {
    /// Whether mpv may draw this track's words with those letters: Chinese, Japanese for its kanji, and a styled file in
    /// any language, for its signs and songs.
    static func helps(_ track: MediaStream?) -> Bool {
        EngineChoice.keepsStyle(track) || languages.contains { $0 == TrackLabels.languageCode(track?.language) }
    }
    private static let languages = ["zho", "yue", "jpn"].map(TrackLabels.languageCode)

    /// The font the system turns to for a Chinese letter, with the shapes of the person's own region. Asked with one that
    /// Japanese hasn't got: for the others a Japanese phone has a font of its own.
    static var system: CTFont {
        let latin = CTFontCreateWithName("Helvetica" as CFString, unitsPerEm, nil)
        return CTFontCreateForString(latin, "们" as CFString, CFRange(location: 0, length: 1))
    }
    private static let unitsPerEm = 1000.0

    /// The file for this version of the system and this region.
    static var name: String {
        "\(CTFontCopyPostScriptName(system)) \(ProcessInfo.processInfo.operatingSystemVersionString).ttf"
    }

    /// The folder with the file in it, for mpv's `sub-fonts-dir`. The file is made where it isn't there: half a second,
    /// once for each version of the system. nil when the letters can be read as they are, or no file could be made.
    @concurrent static func folder(in caches: URL) async -> URL? {
        let (font, name, files) = (system, name, FileManager.default)
        guard CTFontHasTable(font, 0x6876_676C) else { return nil }
        let folder = caches.appending(path: KinofinInfo.bundleIdentifier).appending(path: "fonts")
        if files.fileExists(atPath: folder.appending(path: name).path) { return folder }
        guard let data = file(from: font) else { return nil }
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            // libass reads every file here: an earlier system's goes.
            for old in try files.contentsOfDirectory(atPath: folder.path) where old != name {
                try files.removeItem(at: folder.appending(path: old))
            }
            try data.write(to: folder.appending(path: name), options: .atomic)
            return folder
        } catch { return nil }
    }

    /// `characters` of `font` as a TrueType file; all it has when nil. The tables are as OpenType 1.9 describes them.
    static func file(from font: CTFont, of characters: [UInt32]? = nil) -> Data? {
        let parts = letters((characters ?? all(in: font)).sorted(), in: font)
        let codes = parts.flatMap(\.codes)
        guard !codes.isEmpty, codes.count < 0xFFFF,
            let os2 = CTFontCopyTable(font, CTFontTableTag(kCTFontTableOS2), []) as Data?
        else { return nil }
        let bounds = parts.reduce(CGRect.null) { $0.union($1.bounds) }
        let (left, bottom, right, top) = (Int(bounds.minX), Int(bounds.minY), Int(bounds.maxX), Int(bounds.maxY))
        let (glyphs, em) = (codes.count + 1, Int(unitsPerEm))

        // Glyph 0 is for what isn't there: empty, so libass goes on to the next font.
        var (glyf, loca, hmtx) = (Bytes(), Bytes(longs: 0, 0), Bytes(shorts: em, 0))
        for part in parts {
            for end in part.ends { loca.long(glyf.values.count + end) }
            glyf.values += part.glyf.values
            hmtx.values += part.hmtx.values
        }

        var head = Bytes(longs: 0x10000, 0x10000, 0, 0x5F0F_3CF5)
        for value in [3, em, 0, 0, 0, 0, 0, 0, 0, 0, left, bottom, right, top, 0, 8, 2, 1, 0] { head.short(value) }

        let (ascent, descent) = (Int(CTFontGetAscent(font).rounded()), Int(CTFontGetDescent(font).rounded()))
        var hhea = Bytes(longs: 0x10000)
        for value in [ascent, -descent, 0, em, left, 0, right, 1, 0, 0, 0, 0, 0, 0, 0, glyphs] { hhea.short(value) }

        var maxp = Bytes(longs: 0x10000)
        let (points, contours) = (parts.map(\.points).max() ?? 0, parts.map(\.contours).max() ?? 0)
        for value in [glyphs, points, contours, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0] { maxp.short(value) }

        // Runs of letters that follow each other: their glyphs do too.
        var runs: [(first: UInt32, last: UInt32, glyph: Int)] = []
        for (index, code) in codes.enumerated() {
            if let last = runs.last, last.last + 1 == code {
                runs[runs.count - 1].last = code
            } else {
                runs.append((code, code, index + 1))
            }
        }
        var cmap = Bytes(shorts: 0, 1, 3, 10, 0, 12, 12, 0)
        for value in [16 + 12 * runs.count, 0, runs.count] { cmap.long(value) }
        for run in runs { for value in [Int(run.first), Int(run.last), run.glyph] { cmap.long(value) } }

        let tables: [(tag: String, values: [UInt8])] = [
            ("OS/2", Array(os2)), ("cmap", cmap.values), ("glyf", glyf.values), ("head", head.values),
            ("hhea", hhea.values), ("hmtx", hmtx.values), ("loca", loca.values), ("maxp", maxp.values),
            ("name", names()), ("post", Bytes(longs: 0x30000, 0, 0, 0, 0, 0, 0, 0).values),
        ]
        var (index, body) = (Bytes(longs: 0x10000), [UInt8]())
        for value in [tables.count, 128, 3, tables.count * 16 - 128] { index.short(value) }
        for (tag, values) in tables {
            index.values += Array(tag.utf8)
            for value in [0, 12 + tables.count * 16 + body.count, values.count] { index.long(value) }
            body += values + [UInt8](repeating: 0, count: -values.count & 3)
        }
        return Data(index.values + body)
    }

    private static func all(in font: CTFont) -> [UInt32] {
        let set = CTFontCopyCharacterSet(font) as CharacterSet
        return (0...16).filter { set.hasMember(inPlane: $0) }.flatMap { plane in
            (UInt32(plane) << 16...UInt32(plane) << 16 | 0xFFFF).filter { Unicode.Scalar($0).map(set.contains) == true }
        }
    }

    /// What the file calls itself: each family the system may answer with or a style may name, so libass finds the letters
    /// under it. A name table has one family for each language, and libass reads them all.
    private static func names() -> [UInt8] {
        let families = ["PingFang SC", "PingFang TC", "PingFang HK", "PingFang MO"]
        let all: [(language: Int, id: Int, text: String)] =
            [(0x409, 1, families[0]), (0x409, 2, "Regular"), (0x409, 4, "Kinofin Han"), (0x409, 6, "KinofinHan")]
            + families.dropFirst().enumerated().map { (0x809 + $0.offset * 0x400, 1, $0.element) }
        var (records, texts) = (Bytes(shorts: 0, all.count, 6 + all.count * 12), [UInt8]())
        for name in all {
            let bytes = name.text.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
            for value in [3, 1, name.language, name.id, bytes.count, texts.count] { records.short(value) }
            texts += bytes
        }
        return records.values + texts
    }

    /// A slice for each core: one letter after the other took 1.7 s on a Mac, and somebody waits for the subtitles.
    private static func letters(_ characters: [UInt32], in font: CTFont) -> [Letters] {
        let size = characters.count / (ProcessInfo.processInfo.activeProcessorCount * 4) + 1
        let slices = stride(from: 0, to: characters.count, by: size).map {
            characters[$0..<min($0 + size, characters.count)]
        }
        // Core Text's fonts are read from any thread.
        nonisolated(unsafe) let font = font
        let done = Mutex([Int: Letters]())
        DispatchQueue.concurrentPerform(iterations: slices.count) { slice in
            let letters = Letters(slices[slice], in: font)
            done.withLock { $0[slice] = letters }
        }
        return done.withLock { parts in slices.indices.compactMap { parts[$0] } }
    }

    /// Some of the letters, as the tables have them.
    private struct Letters: Sendable {
        var (glyf, hmtx) = (Bytes(), Bytes())
        /// Where each letter ends in `glyf`.
        var ends: [Int] = []
        var codes: [UInt32] = []
        var (points, contours, bounds) = (0, 0, CGRect.null)

        init(_ characters: ArraySlice<UInt32>, in font: CTFont) {
            glyf.values.reserveCapacity(characters.count * 400)
            for code in characters {
                let units = Unicode.Scalar(code).map { Array($0.utf16) } ?? []
                var (glyphs, advance) = ([CGGlyph](repeating: 0, count: 2), CGSize.zero)
                guard CTFontGetGlyphsForCharacters(font, units, &glyphs, units.count), glyphs[0] != 0 else { continue }
                CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, &advance, 1)
                let shape = Shape(CTFontCreatePathForGlyph(font, glyphs[0], nil))
                shape.write(to: &glyf)
                (points, contours) = (max(points, shape.points.count), max(contours, shape.ends.count))
                bounds = bounds.union(shape.bounds)
                ends.append(glyf.values.count)
                hmtx.short(Int(advance.width.rounded()))
                hmtx.short(shape.ends.isEmpty ? 0 : Int(shape.bounds.minX))
                codes.append(code)
            }
        }
    }

    /// One letter: points on the curve and beside it.
    private struct Shape {
        var points: [(x: Int, y: Int, on: Bool)] = []
        /// The last point of each contour.
        var ends: [Int] = []
        var bounds = CGRect.null

        /// nil: a space.
        init(_ path: CGPath?) {
            var (start, at) = (0, CGPoint.zero)
            path?.applyWithBlock { element in
                let step = element.pointee
                switch step.type {
                case .moveToPoint:
                    (start, at) = (points.count, step.points[0])
                    add(at, on: true)
                case .addLineToPoint:
                    at = step.points[0]
                    add(at, on: true)
                case .addQuadCurveToPoint:
                    let (control, end) = (step.points[0], step.points[1])
                    // Straight sides come as curves too, half of all points: how far the control lies off the line.
                    let across = (control.x - at.x) * (end.y - at.y) - (control.y - at.y) * (end.x - at.x)
                    if abs(across) > 0.5 * max(1, hypot(end.x - at.x, end.y - at.y)) { add(control, on: false) }
                    at = end
                    add(at, on: true)
                case .closeSubpath:
                    // Closed by itself: the first point isn't said again.
                    while points.count - start > 1, let last = points.last, last.on, last == points[start] {
                        points.removeLast()
                    }
                    if points.count - start < 3 { points.removeSubrange(start...) }
                    if points.count > start { ends.append(points.count - 1) }
                // Cubic curves, which this font has none of and TrueType can't say.
                case .addCurveToPoint: break
                @unknown default: break
                }
            }
            for point in points { bounds = bounds.union(CGRect(x: point.x, y: point.y, width: 0, height: 0)) }
        }

        private mutating func add(_ point: CGPoint, on: Bool) {
            points.append((Int(point.x.rounded()), Int(point.y.rounded()), on))
        }

        func write(to glyf: inout Bytes) {
            guard !ends.isEmpty else { return }
            glyf.short(ends.count)
            for value in [bounds.minX, bounds.minY, bounds.maxX, bounds.maxY] { glyf.short(Int(value)) }
            for end in ends { glyf.short(end) }
            glyf.short(0)
            var (xs, ys, last) = (Bytes(), Bytes(), (x: 0, y: 0))
            for point in points {
                var flag: UInt8 = point.on ? 1 : 0
                // A step of 0 isn't written, a short one takes a byte.
                func step(_ step: Int, to bytes: inout Bytes, short: UInt8, same: UInt8) {
                    if step == 0 {
                        flag |= same
                    } else if abs(step) < 256 {
                        flag |= short | (step > 0 ? same : 0)
                        bytes.values.append(UInt8(abs(step)))
                    } else {
                        bytes.short(step)
                    }
                }
                step(point.x - last.x, to: &xs, short: 2, same: 16)
                step(point.y - last.y, to: &ys, short: 4, same: 32)
                last = (point.x, point.y)
                glyf.values.append(flag)
            }
            glyf.values += xs.values + ys.values
            glyf.values += [UInt8](repeating: 0, count: -glyf.values.count & 3)
        }
    }

    /// Big-endian, as a font's tables are.
    private struct Bytes: Sendable {
        var values: [UInt8] = []

        init() {}
        init(shorts: Int...) { for value in shorts { short(value) } }
        init(longs: Int...) { for value in longs { long(value) } }

        mutating func short(_ value: Int) {
            values.append(UInt8(truncatingIfNeeded: value >> 8))
            values.append(UInt8(truncatingIfNeeded: value))
        }
        mutating func long(_ value: Int) {
            short(value >> 16)
            short(value)
        }
    }
}
