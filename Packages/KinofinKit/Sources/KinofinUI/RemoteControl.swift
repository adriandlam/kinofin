import AppKit
import Foundation
import KinofinKit
import KinofinModels

/// This Mac as a target other devices control through the servers: one `RemoteSession` per signed-in
/// server, and the commands from all of them routed to the library and the player.
@MainActor final class RemoteControl {
    private var sessions: TargetSessions!
    /// Brings the main window forward; tests leave windows alone.
    private let raise: @MainActor () -> Void
    weak var library: LibraryModel?
    /// Off, a session is there for a TV channel alone (`AppModel.syncRemote`).
    private var takesCommands = true
    private var activity: NSObjectProtocol?
    private var wake: NSObjectProtocol?
    private var network: Task<Void, Never>?

    init(
        open: @escaping SocketOpener,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        raise: @escaping @MainActor () -> Void = RemoteControl.bringForward
    ) {
        self.raise = raise
        sessions = TargetSessions(open: open, sleep: sleep) { [weak self] server, user, command in
            // A connection that is only kept for a channel can be the last person's, and their remotes have no say over
            // what this one plays.
            guard let self, library?.accounts.first(where: { $0.serverID == server })?.userID == user else { return }
            handle(command, from: server)
        }
        // A socket from before sleep, or from the network that was, may look open and be dead: a new one at once.
        wake = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) {
            [weak self] _ in MainActor.assumeIsolated { self?.reconnect() }
        }
        // Only a move to another network: the system reports far more than that, and each reconnect dropped what
        // a remote sent meanwhile (2026-12-05).
        network = Task { [weak self] in
            var last: NetworkState?
            for await state in networkStates() {
                if Self.moved(from: last, to: state) { self?.reconnect() }
                if state.up { last = state }
            }
        }
    }

    /// Up on a network other than the last one it was up on; the first report is the network it starts on.
    nonisolated static func moved(from last: NetworkState?, to state: NetworkState) -> Bool {
        guard let last, state.up else { return false }
        return state.network != last.network
    }

    isolated deinit {
        network?.cancel()
        if let wake { NSWorkspace.shared.notificationCenter.removeObserver(wake) }
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
    }

    var isRunning: Bool { sessions.isRunning }

    /// A session for each of `clients`' servers, and none for any other; a server whose address, user, token or this
    /// Mac's name changed gets a new one.
    func sync(_ clients: [(serverID: String, client: JellyfinClient)], takesCommands: Bool = true) {
        self.takesCommands = takesCommands
        sessions.sync(
            clients, capabilities: takesCommands ? .mac : .controller, held: library?.channelServers ?? [])
        hold(sessions.isRunning)
    }

    func reconnect() {
        // Before a socket opens: the Mac may be on another network than the one it slept on.
        library?.session.askAgain()
        library?.seerr.askAgain()
        sessions.reconnect(except: library?.channelServers ?? [])
    }

    /// App Nap would hold back the 20 s keepalive and the server would drop this Mac; idle sleep stays allowed, and a
    /// sleeping Mac drops out, honestly.
    private func hold(_ on: Bool) {
        if on, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep, reason: "Other devices can control Kinofin")
        } else if !on, let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }

    /// One command, from either server: Play and DisplayContent through the library, Stop closes the player, the rest
    /// to the player on screen.
    func handle(_ command: RemoteCommand, from server: String) {
        // `.connected` is no command: the report that follows tells a new session of the channel it is there for.
        guard let library, takesCommands || command == .connected else { return }
        // Not while something plays here: Home asks again as the player closes.
        if case .titlesChanged(let titles, let folders) = command {
            guard library.playing == nil, !library.titles.isOwn(titles, folders: folders, from: server) else { return }
            Task { await library.titlesChanged([server: .init(titles: titles, folders: folders)]) }
            return
        }
        // Nor behind another app, where nobody sees it: Home asks as Kinofin comes to the front. Beside a film in
        // Picture in Picture it is there.
        if command == .libraryChanged {
            guard library.playing == nil || library.playerMinimized, library.health.foreground else {
                return library.homeModel.note([server: .all])
            }
            Task { await library.titlesChanged([server: .all]) }
            return
        }
        TargetCommandRouter.route(command, from: server, combineMessageHeader: false, actions: .init(
            play: { request, server in
                Task {
                    await library.playRemote(request, from: server)
                    if library.playing != nil { self.raise() }
                }
            },
            stop: { library.closePlayer() },
            showContent: { id, server in
                Task {
                    await library.showRemote(id, from: server)
                    self.raise()
                }
            },
            showMessage: { title, detail in
                library.cards.show(CornerCard(symbol: "text.bubble.fill", symbolColor: .secondary, title: title, detail: detail))
            },
            reportNow: { library.activePlayer?.reportNow() },
            control: { command, server in
                guard library.playing != nil else { return }
                library.activePlayer?.remote(command, from: server)
            }
        ))
    }

    /// The window forward without taking the screen: no activation, so another app's full screen stays where it is.
    static func bringForward() {
        guard let window = NSApplication.shared.windows.first(where: { $0.frameAutosaveName == RootView.frameAutosaveName }) else {
            return
        }
        if NSApplication.shared.isHidden { NSApplication.shared.unhideWithoutActivation() }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.orderFrontRegardless()
    }
}
