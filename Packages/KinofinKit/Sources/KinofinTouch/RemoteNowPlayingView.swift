#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI
import UIKit

/// Only this wrapper reads the model; the screen and accessory can also draw fixtures.
struct RemoteNowPlayingView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(TouchAway.self) private var away
    @Environment(HomeModel.self) private var home
    @Environment(\.undoManager) private var undo
    @Environment(RemoteModel.self) private var remote
    @Environment(TouchPlayback.self) private var playback
    @Environment(\.scenePhase) private var scenePhase
    @State var deviceID: String
    var close: (() -> Void)? = nil
    @State private var showingEpisodes = false
    @State private var episodes = EpisodesModel()
    @State private var followedMove: UUID?
    /// Playback is moving here: Now Playing closes once it plays here, or says why it didn't.
    @State private var pulling = false
    @State private var pullIssue: String?

    private func finish() { if let close { close() } else { dismiss() } }

    /// Play Here: nothing playing there just chooses this iPhone or iPad; a title playing moves here first (`pull`).
    private func playHere(_ target: RemoteTarget) {
        remote.choose(.phone, from: target)
        if remote.destination == .phone { finish() } else { pulling = true }
    }

    private var target: RemoteTarget? {
        let id = remote.moveResult.flatMap { $0.id == followedMove ? $0.selectedID : nil } ?? deviceID
        return remote.targets.first { $0.id == id }?.target
            ?? remote.move.flatMap { $0.source.id == id ? $0.source : nil }
    }
    private func watchedItem(_ target: RemoteTarget) -> MergedItem? {
        guard let serving = target.servingSession, let playing = serving.session.nowPlayingItem, !playing.id.isEmpty else { return nil }
        if let item = remote.playingItems[target.id],
            item.copies.contains(where: { $0.serverID == serving.serverID && $0.item.id == playing.id }) { return item }
        var item = BaseItem(id: playing.id, name: playing.name, serverID: serving.serverID, type: playing.seriesName == nil ? .movie : .episode)
        item.userData = playing.userData
        item.seriesName = playing.seriesName
        item.indexNumber = playing.indexNumber
        item.parentIndexNumber = playing.parentIndexNumber
        return MergedItem(id: playing.id, copies: [ItemCopy(serverID: serving.serverID, item: item)])
    }

    private var awake: Bool {
        scenePhase == .active && target.map { remote.state(for: $0)?.playing.value == true && remote.state(for: $0)?.paused.value == false } == true
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            if let target {
                let source = remote.previewSource(for: target)
                let item = watchedItem(target)
                let watched = item.map { home.projectWatched($0).isPlayed }
                NowPlayingView(
                    presentation: remote.presentation(for: target, at: context.date, watched: watched),
                    showDevices: {}, showingEpisodes: $showingEpisodes,
                    episodes: { AnyView(RemoteEpisodesSheet(target: target, model: episodes)) },
                    command: { remote.command($0, for: target) }, close: finish, setPlayed: { played in
                        if let item { TitleUndo.setPlayed(item, played, home: home, undo: undo) }
                    },
                    previewFrame: remote.previews.image(for: source),
                    scrubbing: { ticks in
                        if let ticks, let source {
                            let dragID = remote.previews.beginDrag()
                            Task { await remote.previews.show(at: ticks, source: source, dragID: dragID) }
                        }
                        else { remote.previews.endDrag() }
                    }, watchSkipped: { remote.watchSkipped(for: target) }, playHere: { playHere(target) },
                    retryCommand: remote.canRetryCommand(for: target) ? { Task { await remote.retryCommand(for: target) } } : nil,
                    inspector: close != nil,
                    deviceOptions: { close in
                        AnyView(DeviceSheetView(
                            rows: remote.deviceRows(source: target, idiom: DeviceIdiom.current),
                            select: {
                                // This iPhone or iPad: as Play Here does, Now Playing goes once it plays here.
                                if $0 == .phone { close(); playHere(target); return }
                                remote.choose($0, from: target)
                                if let move = remote.move { followedMove = move.id }
                                else if case .target(let id) = $0 { deviceID = id }
                                close()
                            }, close: close))
                    })
                    .id(target.deviceID)
                    .task(id: source?.key) { if let source { await remote.previews.prepare(source) } }
            }
        }
        .watchedFailureAlert(home, active: close == nil)
        .onChange(of: playback.moving) { was, now in
            guard pulling, was, !now else { return }
            pulling = false
            if playback.player != nil { finish() } else { pullIssue = playback.moveIssue }
        }
        // Refused before it began: `moving` never changed.
        .onChange(of: playback.moveIssue) { _, issue in
            guard pulling, !playback.moving, let issue else { return }
            pulling = false
            pullIssue = issue
        }
        .alert("Couldn’t Play Here", isPresented: Binding(presence: $pullIssue)) {
            Button("OK", role: .cancel) {}
        } message: { Text(pullIssue ?? "") }
        .task(id: deviceID) { await away.begin(deviceID) }
        // A title playing on this device, pulled here or with this in the iPad's column beside it, may be keeping the
        // screen awake by itself.
        .onChange(of: awake, initial: true) { _, value in
            UIApplication.shared.isIdleTimerDisabled = value || playback.player?.showsPlaying == true
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = playback.player?.showsPlaying == true
            if remote.onScreen == deviceID { remote.onScreen = nil }
        }
        .onChange(of: target?.nowPlayingItem?.id) { _, _ in showingEpisodes = false }
        .onChange(of: remote.move?.id, initial: true) { _, _ in
            if let move = remote.move, move.source.id == deviceID || move.destination.id == deviceID { followedMove = move.id }
        }
        .onChange(of: target?.id, initial: true) { _, id in
            if let id { (deviceID, remote.onScreen) = (id, id) } else { finish() }
        }

    }
}

#endif
