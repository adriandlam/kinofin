#if os(iOS)
import Foundation
import KinofinKit
import KinofinModels
import Network
import Observation
import SwiftUI

@MainActor @Observable final class TouchPrefetch {
    static let shared = TouchPrefetch()

    private var connected = false
    private var constrained = false
    private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    private let monitor = NWPathMonitor()
    private var active = 0
    private var waiting: [UUID: AsyncStream<Void>.Continuation] = [:]

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let connected = path.status == .satisfied
            let constrained = path.isConstrained
            Task { @MainActor in
                self?.connected = connected
                self?.constrained = constrained
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.kinofin.prefetch-path"))
        Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: .NSProcessInfoPowerStateDidChange) {
                self?.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
        }
    }

    var allowed: Bool {
        TitlePrefetchRules.allows(lowPower: lowPower, constrained: constrained, connected: connected)
    }

    func pictures(_ requests: [URLRequest]) async {
        guard allowed, !Task.isCancelled else { return }
        await TouchPictures.prefetch(requests)
    }

    /// `once`: `TitlePageCache.pageAhead`'s.
    func title(_ item: MergedItem, home: HomeModel, down: Set<String>, once: Bool = false) async {
        let servers = home.servers
        let accounts = GridRules.accountIDs(servers)
        guard ItemKind.titlesAndEpisodes.contains(item.representative.type),
            servers.contains(where: { server in !down.contains(server.id) && item.copies.contains { $0.serverID == server.id } }) else { return }

        while allowed && !Task.isCancelled && active >= TitlePrefetchRules.maxConcurrent {
            let id = UUID()
            let (updates, continuation) = AsyncStream<Void>.makeStream()
            waiting[id] = continuation
            for await _ in updates {}
            waiting[id] = nil
        }
        guard allowed, !Task.isCancelled, GridRules.accountIDs(home.servers) == accounts else { return }
        guard let model = home.titlePages.pageAhead(item, home: home.snapshot, servers: servers, down: down, once: once) else { return }
        active += 1
        defer {
            active -= 1
            for waiter in waiting.values { waiter.finish() }
        }
        async let knownArt: Void = artwork(for: model.merged, servers: servers, down: down)
        await model.prefetch(servers: servers, down: down)
        await knownArt
        if once { home.titlePages.note(model, for: item, home: home.snapshot, servers: servers, down: down) }
        if model.isFresh {
            await artwork(for: model.merged, servers: servers, down: down)
        }
    }

    private func artwork(for item: MergedItem, servers: [SignedInServer], down: Set<String>) async {
        guard allowed, !Task.isCancelled else { return }
        let requests: [ImageKind] = [.backdrop, .logo]
        await withTaskGroup(of: Void.self) { group in
            for kind in requests {
                guard let request = PagePresentation.artwork(item, kind: kind, servers: servers, down: down) else { continue }
                let pixels = kind == .logo ? 720 : TouchPictures.openingBackdropPixels
                group.addTask { await TouchPictures.warm(request, pixels: pixels) }
            }
        }
    }
}

private struct TitleWarming: ViewModifier {
    let items: [MergedItem]
    let once: Bool
    @Environment(HomeModel.self) private var home: HomeModel?
    @Environment(RemoteModel.self) private var remote: RemoteModel?
    @Environment(\.scenePhase) private var scenePhase

    private struct Work: Equatable {
        let items: [MergedItem]
        let accounts: [String]
        let down: Set<String>
    }

    func body(content: Content) -> some View {
        let gate = TouchPrefetch.shared
        let work = work(allowed: gate.allowed && scenePhase == .active)
        content.task(id: work, priority: .utility) { [once] in
            guard let home, let work else { return }
            await withTaskGroup(of: Void.self) { group in
                for item in work.items {
                    group.addTask { await gate.title(item, home: home, down: work.down, once: once) }
                }
            }
        }
    }

    private func work(allowed: Bool) -> Work? {
        guard allowed, !items.isEmpty, let home else { return nil }
        return Work(items: items, accounts: GridRules.accountIDs(home.servers),
            down: home.failingIDs.union(remote?.disconnectedServerIDs ?? []))
    }
}

struct PressTitleWarming: ViewModifier {
    let item: MergedItem
    let pressed: Bool
    @State private var visible = true
    @State private var warming = false

    func body(content: Content) -> some View {
        content
            .onScrollVisibilityChange(threshold: 0.1) { visible = $0; if !$0 { warming = false } }
            .onChange(of: pressed) { _, on in if on { warming = true } }
            .task(id: pressed) {
                guard !pressed, warming else { return }
                // The button releases just before its destination can take over the request.
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                warming = false
            }
            .prefetchTitles(visible && warming ? [item] : [])
    }
}

private struct ArtworkAhead: ViewModifier {
    let landscape: Bool
    let requests: () -> [URLRequest]
    @Environment(\.images) private var images
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    @State private var visible = false
    /// What this tile's own picture is decoded to (`HomePicture`): the covers ahead are asked for at that size, or each
    /// would be fetched twice.
    @State private var pixels = 0

    func body(content: Content) -> some View {
        let gate = TouchPrefetch.shared
        let ahead = visible && pixels > 0 && gate.allowed && scenePhase == .active ? requests() : []
        content
            .onScrollVisibilityChange(threshold: 0.2) { visible = $0 }
            // The tile is as wide as its picture, which is that much and half again high unless it is a wide one.
            .onGeometryChange(for: Int.self) { [landscape, displayScale] tile in
                PictureSize.bucket(longSide: tile.size.width * (landscape ? 1 : 1.5), scale: displayScale)
            } action: { pixels = $0 }
            .task(id: [AnyHashable(ahead), pixels], priority: .utility) {
                if !ahead.isEmpty { await images.prefetch(ahead.map { PictureSize.cover($0, pixels: pixels) }) }
            }
    }
}

extension View {
    /// `once`: titles that go round by themselves, each page asked for until it has come whole.
    func prefetchTitles(_ items: [MergedItem], once: Bool = false) -> some View {
        modifier(TitleWarming(items: items, once: once))
    }

    /// `landscape`: the tiles are wide ones, whatever their pictures are.
    ///
    /// Behind the tile, not an if/else round it: with one, SwiftUI can't tell that a tile is one view, and a grid half way
    /// down made every tile above the screen again at each redraw to count them. A Home shelf's tiles were new ones, pictures
    /// and all, each time it came into view.
    func prefetchArtwork<Row>(in rows: [Row], after index: Int, count: Int, stride: Int = 1,
        enabled: Bool, landscape: Bool = false, request: @escaping (Row) -> URLRequest?) -> some View {
        background {
            if enabled && index.isMultiple(of: stride) {
                // It holds the rows ahead alone: SwiftUI compares what a closure holds, and this was the whole library.
                Color.clear.modifier(ArtworkAhead(landscape: landscape) { [rows = Array(rows.dropFirst(index + stride).prefix(count))] in
                    rows.compactMap(request)
                })
            }
        }
    }
}
#endif
