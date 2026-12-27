#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI
import UIKit

/// The first time Kinofin opens on an iPad (`Pad-Target.png`): its name, and whether other devices may play here.
/// Settings › General › Remote Control has both afterwards.
struct PadTargetPrompt: View {
    let done: () -> Void
    @Environment(SettingsModel.self) private var settings
    @AppStorage(Preferences.Key.padAllowsRemoteControl.rawValue) private var allowed = Preferences.Default.padAllowsRemoteControl
    @State private var name = ""

    var body: some View {
        PadTargetCard(name: $name, allowed: $allowed, done: done)
            .onAppear { name = settings.identity.deviceName }
            // Saved however the card goes (Done, Return or a swipe), as the switch beside it applies at once.
            .onDisappear {
                let chosen = PadTargetRules.name(name)
                if chosen != settings.identity.deviceName { Task { await settings.setDeviceName(chosen) } }
            }
    }
}

struct PadTargetCard: View {
    @Binding var name: String
    @Binding var allowed: Bool
    let done: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "ipad.landscape").font(.largeTitle.weight(.light))
                .padding(.bottom, 14).accessibilityHidden(true)
            Text("Name This iPad").font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
            Text(PadTargetRules.prompt).font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).padding(.top, 6)
            TextField("iPad", text: $name)
                .textInputAutocapitalization(.words).autocorrectionDisabled().submitLabel(.done)
                .padding(.horizontal, 20).frame(minHeight: 52)
                .background(.fill.tertiary, in: .capsule)
                .accessibilityLabel("iPad name")
                .padding(.top, 22)
            Toggle(PadTargetRules.allowTitle, isOn: $allowed)
                .padding(.horizontal, 20).frame(minHeight: 52)
                .background(.fill.tertiary, in: .capsule)
                .padding(.top, 14)
            // The switch plays its own; Done only closes the screen.
            Button {
                done()
            } label: {
                Text("Done").frame(maxWidth: .infinity)
            }
            .primaryButton().controlSize(.large)
            .padding(.top, 22)
        }
        .padding(24)
        // Narrower in a narrow window (Slide Over, a small one), 500 in a wide one.
        .frame(idealWidth: 500, maxWidth: 500)
        .foregroundStyle(.primary)
        .onSubmit(done)
        .preferredColorScheme(.dark)
    }
}

/// Target sockets exist only in the foreground and only after the owner opts in: in the background
/// its session drops.
struct PadTargetHost: ViewModifier {
    @Environment(SignedInAccounts.self) private var accounts
    @Environment(TouchPlayback.self) private var playback
    @Environment(TouchAway.self) private var away
    @Environment(HomeModel.self) private var home
    @Environment(\.inFront) private var inFront
    @AppStorage(Preferences.Key.padAllowsRemoteControl.rawValue) private var allowed = Preferences.Default.padAllowsRemoteControl
    @AppStorage(Preferences.Key.padAskedRemoteControl.rawValue) private var asked = Preferences.Default.padAskedRemoteControl
    @State private var sessions: TargetSessions?
    @State private var commandTask: Task<Void, Never>?

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    func body(content: Content) -> some View {
        content
            .task {
                guard isPad else { return }
                let accounts = accounts, playback = playback, away = away, home = home
                let command = $commandTask
                let receive: @MainActor (RemoteCommand, String) -> Void = { received, server in
                    // Read when the command comes: the switch may have gone off since.
                    let prefs = Preferences.shared
                    guard prefs.padAllowsRemoteControl, prefs.padAskedRemoteControl else { return }
                    Self.receive(
                        received, from: server, accounts: accounts, playback: playback, away: away, home: home, task: command)
                }
                away.targetCommand = receive
                sessions = TargetSessions(open: URLSessionSocket.open) { server, received in receive(received, server) }
                sync()
                var last: NetworkState?
                for await state in networkStates() {
                    if let last, state.up, state.network != last.network { sessions?.reconnect() }
                    if state.up { last = state }
                }
            }
            .onChange(of: accounts.serversRevision) { _, _ in sync() }
            .onChange(of: allowed) { _, _ in sync() }
            .onChange(of: asked) { _, _ in sync() }
            .onChange(of: inFront) { _, _ in sync() }
            .onDisappear { sessions?.sync([]); sessions = nil; away.targetCommand = nil; commandTask?.cancel() }
    }

    private func sync() {
        guard isPad, let sessions else { return }
        let registers = isPad && allowed && asked && inFront
        sessions.sync(registers ? accounts.servers.map { ($0.id, $0.client) } : [])
        guard !registers else { return }
        commandTask?.cancel()
        // The controller's own socket stays open in the foreground; without this the last capabilities would keep
        // the iPad in other devices' lists after the switch goes off.
        // After the target sockets close, or a late target post could land on top.
        if inFront {
            let clients = accounts.servers.map(\.client)
            Task {
                await sessions.idle()
                for client in clients { try? await client.postCapabilities(.controller) }
            }
        }
    }

    private static func receive(_ command: RemoteCommand, from server: String, accounts: SignedInAccounts, playback: TouchPlayback,
        away: TouchAway, home: HomeModel, task: Binding<Task<Void, Never>?>) {
        // The server tells one of the iPad's two sockets, whichever spoke last.
        if case .titlesChanged(let titles, let folders) = command { return away.titlesChanged(titles, folders: folders, from: server) }
        TargetCommandRouter.route(command, from: server, combineMessageHeader: true, actions: .init(
            play: { request, server in
                task.wrappedValue?.cancel()
                task.wrappedValue = Task {
                    await playback.receive(
                        request, from: server, servers: accounts.servers, down: home.failingIDs, display: .current())
                }
            },
            stop: {
                task.wrappedValue?.cancel()
                Task { await playback.close() }
            },
            showContent: { id, server in
                Task {
                    if let client = accounts.servers.first(where: { $0.id == server })?.client,
                        let item = try? await client.item(id: id) {
                        away.item = MergedItem(serverID: server, item: item)
                    }
                }
            },
            showMessage: { message, _ in
                // Browsing, it is the app's alert: a message is never dropped for want of a player.
                if let player = playback.player { player.showNotice(message, for: .seconds(5)) } else { away.issue = message }
            },
            reportNow: { playback.player?.reportNow() },
            control: { command, server in playback.player?.remote(command, from: server) }
        ))
    }
}

extension EnvironmentValues {
    /// `HomeModel.isInFront`, for what goes on behind Control Center, where `scenePhase` isn't active.
    @Entry public var inFront = true
}

extension View {
    /// The iPad as a target other devices control through the servers, as the Mac is.
    public func padTarget() -> some View { modifier(PadTargetHost()) }
}
#endif
