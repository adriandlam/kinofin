#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

/// Two loaders on iPhone and iPad (owner, 2026-12-20). Apple's spinner is for playback and for a whole page or section
/// loading, and pull to refresh stays the system's. Kinofin's own ring, `small`, is for a wait inside a button or a row.
/// The spinner has one size everywhere, set here so that no caller can: the player's was `.large` in build 23, "looks
/// huge" (owner, 2026-12-21), and again in build 25 (owner, 2026-12-23).
struct LoadingIndicator: View {
    var small = false
    /// The ring's colour. The system's small spinner was grey wherever it sat, and the app's tint is its white accent,
    /// which a Settings row must not take: so grey unless a caller asks, as the white buttons do with `.tint(.black)`.
    var colour: Color? = nil
    @ScaledMetric private var size = 16.0
    @ScaledMetric private var line = 2.5
    @State private var turning = false

    var body: some View {
        if small {
            // No larger than 22 points, about the largest text size short of the accessibility ones: it sits in bar
            // buttons too, whose text doesn't grow, and the system's spinner it replaced never did.
            let size = min(self.size, 22)
            let line = self.line * size / self.size
            ZStack {
                Circle().stroke(.tint.opacity(0.25), lineWidth: line)
                Circle().trim(from: 0, to: 0.28).stroke(.tint, style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(turning ? 360 : 0))
                    .animation(TouchMotion.loaderSpin, value: turning)
            }
            // Half the line in, so the stroke stays inside the ring's size.
            .padding(line / 2).frame(width: size, height: size)
            .tint(colour ?? .secondary)
            .onAppear { turning = true }
            // VoiceOver meets the system's spinner, so a caller's own label or `accessibilityHidden` wins as it did.
            .accessibilityRepresentation { ProgressView("Loading") }
        } else if let colour {
            ProgressView().tint(colour).controlSize(.regular)
        } else {
            ProgressView().controlSize(.regular)
        }
    }

    /// In place of `View.tint`, which this type can't read back: the tint a caller sets on the loader itself is its colour.
    func tint(_ colour: Color) -> LoadingIndicator {
        var copy = self
        copy.colour = colour
        return copy
    }
}

extension View {
    /// A button's words while its request runs: the ring in their place, and the words keep the button's size.
    func waits(_ waiting: Bool, tint: Color? = nil) -> some View {
        opacity(waiting ? 0 : 1).overlay { if waiting { LoadingIndicator(small: true, colour: tint) } }
    }
}

/// Try Again on a page that stays as it is while it asks: a spinner in its place until the answer, then the error tap
/// if the page is still there, as the answer was no (it goes when the answer is yes). Size it from outside: a page's
/// empty state takes `.large`, as Play does.
struct TryAgainButton: View {
    var floating = false
    let retry: @MainActor () async -> Void
    @State private var retrying = false
    @State private var failures = 0

    var body: some View {
        Button("Try Again") {
            retrying = true
            Task { await retry(); retrying = false; failures += 1 }
        }
        .primaryButton(floating: floating)
        // The button's own room, so that what stands under it doesn't move.
        .opacity(retrying ? 0 : 1).disabled(retrying)
        .overlay { if retrying { LoadingIndicator(small: true).accessibilityLabel("Trying Again") } }
        .touchHaptic(.error, trigger: failures)
    }
}

/// Why something here can't play, on one quiet line beside it: no bar over the tab bar, where a mini player sits
/// (HIG feedback: status near the items it describes). Servers are asked again every 30 seconds and whenever the network
/// changes, so Try Again is only for someone who won't wait, and goes when there's no network to try. While servers are
/// asked again it says "Connecting…"; there is no connecting screen, as what's saved shows at once (HIG launching).
struct ServerStatusLine: View {
    let text: String
    let online: Bool
    /// When the server last answered, under the line, as Mail says when it last updated (owner, 2026-12-20).
    var lastReached: Date? = nil
    var connecting = false
    /// The server to sign in to again, where that is what helps: Sign In… in Try Again's place, as Edit Headers… and
    /// Review Certificate… are (`HomeModel.blocked`).
    var signIn: String? = nil
    /// False where only a sign-in helps, and Home has it.
    var canRetry = true
    let retry: @MainActor () async -> Void
    @Environment(\.signInAgain) private var signInAgain
    @State private var retrying = false
    @State private var failures = 0
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(HomeModel.self) private var home: HomeModel?

    var body: some View {
        let connecting = retrying || (online && (connecting || home?.health.connecting == true))
        let signIn = signIn ?? home?.blocked(in: text)
        // Stacked at accessibility sizes, where one line can't hold both.
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    // Four: Seerr's reasons end with what to do about them, and the longest take that on a small iPhone.
                    // Their room is kept while connecting, and the button's below: two lines made one moved the page up.
                    Text(text).lineLimit(stacked ? nil : 4).opacity(connecting ? 0 : 1)
                        .overlay(alignment: .topLeading) { if connecting { Text("Connecting…").fixedSize() } }
                    if let lastReached, online {
                        TimelineView(.periodic(from: lastReached, by: 30)) { time in
                            Text("Last reached \(PageRules.reached(lastReached, now: time.date))").font(.footnote)
                        }
                    }
                }
            } icon: {
                // The spinner takes the symbol's own place, so the words don't move.
                Image(systemName: !online ? "wifi.slash" : signIn == nil && canRetry ? "wifi.exclamationmark" : EmptyStateWords.signedOutSymbol).opacity(connecting ? 0 : 1)
                    .overlay { if connecting { LoadingIndicator(small: true).accessibilityHidden(true) } }
            }
            // Named, or a list's own look sets the symbol larger and the words further in than on other pages.
            .labelStyle(.titleAndIcon).labelIconToTitleSpacing(8)
            .foregroundStyle(.overArtworkSecondary).accessibilityElement(children: .combine)
            if !stacked { Spacer(minLength: 8) }
            if online, canRetry || signIn != nil {
                Button(signIn.map { home?.action(for: $0) ?? "Sign In…" } ?? "Try Again") {
                    if let signIn { return signInAgain(signIn) }
                    retrying = true
                    Task { await retry(); retrying = false; failures += 1 }
                }
                .buttonStyle(.plain).fontWeight(.semibold).fixedSize()
                // 44 pt to tap, without making the line that tall.
                .padding(12).contentShape(.rect).padding(-12)
                .opacity(connecting ? 0 : 1).disabled(connecting).accessibilityHidden(connecting)
            }
        }
        .animation(reduceMotion ? nil : TouchMotion.toggle, value: connecting)
        .font(.subheadline)
        // On an iPad, Try Again stays near what it's about.
        .frame(maxWidth: 560, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
        .touchHaptic(.error, trigger: failures)
    }
}

/// Over a list while a server is away: why titles are missing or grey, and what brings them back.
struct ServersAwayLine: View {
    /// The page's own note, when the servers are there and only this list went unanswered.
    var note: String? = nil
    let retry: @MainActor () async -> Void
    @Environment(HomeModel.self) private var home: HomeModel?
    var body: some View {
        if let line = home?.awayLine {
            ServerStatusLine(text: line.text, online: home?.online ?? true, signIn: line.signIn, canRetry: line.canRetry, retry: retry)
        } else if let note {
            ServerStatusLine(text: note, online: true, retry: retry).task { await home?.findOut() }
        }
    }
}

/// A page with nothing to show because its servers are away or have signed this person out, the same on every page
/// (`HomeModel.blankPage`).
struct ServersUnreachableView: View {
    let serverNames: [String]
    /// The one server this page's list lives on.
    var server: String? = nil
    /// A gallery's own state.
    var page: BlankPage? = nil
    /// Nothing here is downloaded, but the page has a list: shows that (`GridSortChoices.showAllTitle`).
    var showAll: (title: String, run: @MainActor () -> Void)? = nil
    let retry: @MainActor () async -> Void
    @Environment(HomeModel.self) private var home: HomeModel?
    @Environment(\.signInAgain) private var signInAgain
    var body: some View {
        let page = page ?? home?.blankPage(on: server) ?? .unreachable(serverNames)
        content(page).task { await home?.findOut(server.map { [$0] }) }
    }
    @ViewBuilder private func content(_ page: BlankPage) -> some View {
        if page == .connecting {
            ProgressView(page.title).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView {
                Label(page.title, systemImage: page.symbol)
            } description: {
                Text(page.detail(device: DeviceIdiom.current.name))
            } actions: {
                VStack(spacing: 12) {
                    if case .signedOut = page {
                        // Opening the sign-in sheet is navigation: no haptic; first run buzzes once signed in.
                        Button("Sign In…") {
                            if let id = server ?? home?.servers.map(\.id).first(where: { home?.signedOutIDs.contains($0) == true }) { signInAgain(id) }
                        }
                        .primaryButton()
                    } else if case .blocked(let id, _, let status) = page, let action = status.action {
                        Button(action) { signInAgain(id) }.primaryButton()
                    } else {
                        // A spinner in its place while it asks again: the page stays on this state until the servers
                        // answer.
                        TryAgainButton(retry: retry)
                    }
                    if let showAll { Button(showAll.title, action: showAll.run).secondaryButton() }
                }
                .controlSize(.large)
            }
        }
    }
}

extension EnvironmentValues {
    /// Opens the sign-in for a server, by id, that signed this person out (`TouchAppRootView`).
    @Entry var signInAgain: @MainActor (String) -> Void = { _ in }
}
#endif
