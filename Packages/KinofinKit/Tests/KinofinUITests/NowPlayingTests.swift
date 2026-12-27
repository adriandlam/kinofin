import MediaPlayer
import Testing

@testable import KinofinUI

/// MediaPlayer asks for the artwork on its own queue, not the main thread (a crash on Play, 2026-12-01).
@MainActor @Test func artworkFromAnyQueue() async throws {
    let context = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let picture = try #require(context.makeImage())
    nonisolated(unsafe) let artwork = NowPlaying.artwork(picture)
    let size = await withCheckedContinuation { continuation in
        DispatchQueue.global().async { continuation.resume(returning: artwork.image(at: CGSize(width: 4, height: 4))?.size) }
    }
    #expect(size == CGSize(width: 4, height: 4))
}
