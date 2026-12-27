import Foundation
import Libmpv
import Synchronization

/// A converted stream's segments, which mpv reads from the app as if they were a file (`MPVMedia.segments`). mpv calls
/// from a thread of its own and waits there until they have come; only `cancel` may come from another meanwhile, and
/// that just after `close` too.
final class SegmentReader: @unchecked Sendable {
    private let list = Mutex(Data?.none)
    private let there = DispatchSemaphore(value: 0)
    private var fetch: Task<Void, Never>?
    private var at = 0

    init(_ segments: @escaping @Sendable () async -> Data?) {
        fetch = Task {
            let got = await segments()
            list.withLock { $0 = got }
            there.signal()
        }
    }

    /// nil when they couldn't be had, or mpv has given up on them.
    private var whole: Data? {
        there.wait()
        there.signal()
        return list.withLock(\.self)
    }

    var size: Int64 { whole.map { Int64($0.count) } ?? Int64(MPV_ERROR_UNSUPPORTED.rawValue) }

    func read(into buffer: UnsafeMutablePointer<CChar>, upTo count: UInt64) -> Int64 {
        guard let whole else { return -1 }
        let piece = whole.dropFirst(at).prefix(Int(clamping: count))
        piece.withUnsafeBytes { UnsafeMutableRawPointer(buffer).copyMemory(from: $0.baseAddress ?? .init(buffer), byteCount: $0.count) }
        at += piece.count
        return Int64(piece.count)
    }

    /// Without waiting: mpv tries one while it opens the stream, where nothing could call it off.
    func seek(to place: Int64) -> Int64 {
        at = Int(place)
        return place
    }

    func cancel() {
        fetch?.cancel()
        there.signal()
    }

    /// The reader itself stays (`Handle.readers`), a whole film's list doesn't.
    func close() { list.withLock { $0 = nil } }
}

/// What mpv calls to open "kinofin://", the one address `MPVEngine.load` gives it for them.
func openSegments(
    _ handle: UnsafeMutableRawPointer?, _: UnsafeMutablePointer<CChar>?, _ stream: UnsafeMutablePointer<mpv_stream_cb_info>?
) -> Int32 {
    func reader(_ cookie: UnsafeMutableRawPointer?) -> SegmentReader {
        Unmanaged<SegmentReader>.fromOpaque(cookie!).takeUnretainedValue()
    }
    guard let handle = handle.map({ Unmanaged<Handle>.fromOpaque($0).takeUnretainedValue() }), let stream,
        let segments = handle.segments.withLock(\.self)
    else { return MPV_ERROR_LOADING_FAILED.rawValue }
    let opened = SegmentReader(segments)
    handle.readers.withLock { $0.append(opened) }
    stream.pointee.cookie = Unmanaged.passUnretained(opened).toOpaque()
    stream.pointee.read_fn = { reader($0).read(into: $1!, upTo: $2) }
    stream.pointee.seek_fn = { reader($0).seek(to: $1) }
    stream.pointee.size_fn = { reader($0).size }
    stream.pointee.cancel_fn = { reader($0).cancel() }
    stream.pointee.close_fn = { reader($0).close() }
    return 0
}
