import CoreGraphics
import Foundation
import KinofinKit
import Observation

public struct NowPlayingPreviewSource: Sendable {
    public struct Key: Hashable, Sendable {
        public let serverID: String
        public let itemID: String
        public let sourceID: String
    }
    public let key: Key
    public let client: JellyfinClient

    public init(serverID: String, itemID: String, sourceID: String, client: JellyfinClient) {
        key = Key(serverID: serverID, itemID: itemID, sourceID: sourceID)
        self.client = client
    }
}

/// Info survives reopening a title; sheets are retained only for the title on screen, and as the server sent them:
/// decoded, one is 23 MB, and a film of two hours has eight.
@MainActor @Observable public final class NowPlayingPreviewCache {
    private var infos: [NowPlayingPreviewSource.Key: Trickplay] = [:]
    private var loaded: Set<NowPlayingPreviewSource.Key> = []
    private var active: NowPlayingPreviewSource.Key?
    private var sheets: [Int: CGImage] = [:]
    private var current: CGImage?
    @ObservationIgnored private var infoTasks: [NowPlayingPreviewSource.Key: Task<Trickplay?, Never>] = [:]
    @ObservationIgnored private var sheetTasks: [Int: Task<CGImage?, Never>] = [:]
    @ObservationIgnored private var requested: UUID?
    @ObservationIgnored private var dragID: UUID?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var failedSheets: Set<Int> = []
    /// The sheet the finger is on.
    @ObservationIgnored private var nearest = 0

    public init() {}

    public func image(for source: NowPlayingPreviewSource?) -> CGImage? {
        source?.key == active ? current : nil
    }

    public func beginDrag() -> UUID {
        if let dragID { return dragID }
        let id = UUID()
        dragID = id
        return id
    }

    public func endDrag() {
        dragID = nil
        current = nil
        requested = nil
    }

    public func prepare(_ source: NowPlayingPreviewSource) async {
        if active != source.key {
            active = source.key
            generation = UUID()
            failedSheets = []
            sheets = [:]
            current = nil
            dragID = nil
            requested = nil
            for task in sheetTasks.values { task.cancel() }
            sheetTasks = [:]
        }
        guard !loaded.contains(source.key) else { return }
        let task = infoTasks[source.key] ?? Task { try? await source.client.trickplay(itemID: source.key.itemID, sourceID: source.key.sourceID) }
        infoTasks[source.key] = task
        let info = await task.value
        infos[source.key] = info
        loaded.insert(source.key)
        infoTasks[source.key] = nil
    }

    public func show(at ticks: Int64, source: NowPlayingPreviewSource, dragID: UUID) async {
        guard self.dragID == dragID, active == source.key else { return }
        let generation = generation
        let request = UUID()
        requested = request
        // Opening starts the info request; an early drag joins that same request. Only where the finger is once that has
        // come: it passed eight sheets of a film meanwhile, and all eight were loaded, also when it had let go.
        if !loaded.contains(source.key) { await prepare(source) }
        guard self.generation == generation, self.dragID == dragID, requested == request, let info = infos[source.key],
            let frame = info.frame(at: Double(max(0, ticks)) / 10_000_000)
        else { return }
        nearest = frame.sheet
        if sheets[frame.sheet] == nil && !failedSheets.contains(frame.sheet) {
            let task = sheetTasks[frame.sheet] ?? Task { () -> CGImage? in
                guard let data = try? await source.client.trickplaySheet(itemID: source.key.itemID,
                    sourceID: source.key.sourceID, width: info.width, index: frame.sheet)
                else { return nil }
                return await ImageDecoder.open(data)
            }
            sheetTasks[frame.sheet] = task
            let image = await task.value
            guard self.generation == generation, active == source.key, !Task.isCancelled else { return }
            if image == nil { failedSheets.insert(frame.sheet) }
            sheets[frame.sheet] = image
            sheetTasks[frame.sheet] = nil
            // About 1 MB each. Twelve are more than three hours at a picture every ten seconds, so going back asks for
            // nothing again; with one every second a film has a hundred. Nearest to the finger, not to this one: it may
            // have come in after the finger moved on.
            for far in PlayerPolicy.sheetsToDrop(sheets.keys, near: nearest, keep: 12) { sheets[far] = nil }
        }
        guard self.dragID == dragID, requested == request, let sheet = sheets[frame.sheet] else { return }
        let next = await ImageDecoder.decode(frame.rect, of: sheet)
        guard self.dragID == dragID, requested == request else { return }
        switch ScrubPreview.picture(dragging: true, frameAvailable: next != nil, lastFrameAvailable: current != nil) {
        case .frame: current = next
        case .lastFrame, .picture: break
        }
    }
}
