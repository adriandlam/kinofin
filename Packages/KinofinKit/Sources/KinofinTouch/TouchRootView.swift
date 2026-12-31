#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI
import UIKit

public struct TouchRootView: View {
    @Environment(HomeModel.self) private var home
    @Environment(TouchAway.self) private var away
    @Environment(RemoteModel.self) private var remote
    @Environment(TouchPlayback.self) private var playback
    @Environment(SettingsModel.self) private var settings
    @Environment(SeerrModel.self) private var seerr
    @Environment(TraktModel.self) private var trakt
    @Environment(TouchBrowsePreferences.self) private var browse
    @Environment(LibrarySearchModel.self) private var search
    @Environment(TouchDownloads.self) private var downloads
    @State private var nowPlaying: NowPlayingDevice?
    /// Kept by `MiniPlayerWatch`.
    @State private var hasMiniPlayer = false
    /// The inspector as it is now, not as it was when a closing sheet's binding was made: turning the iPad sideways
    /// closes the sheet, whose old binding took Now Playing with it.
    @State private var showsInspector = false
    /// The page a link opened, put away while the player is up.
    @State private var underPlayer: MergedItem?
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.phonePlayerCoverRequested) private var playerCoverRequested

    @Environment(\.scenePhase) private var scenePhase

    public init() {}

    public var body: some View {
        GeometryReader { window in
            shell(inspector: TouchWindowLayout.showsNowPlayingInspector(regular: PadLayout.wide(width), width: window.size.width))
        }
    }

    private func shell(inspector: Bool) -> some View {
        // A new person or server set starts the tabs again, so results, watched marks and the pages opened belong to
        // the current person.
        let people = GridRules.accountIDs(home.servers)
        return TouchShell(
            // The inspector shows what the mini player would; closing it brings the mini player back.
            hasMiniPlayer: hasMiniPlayer && !(inspector && nowPlaying != nil), people: people,
            person: settings.presentation(version: "").person, settingsPage: AnyView(RemoteSettingsView()),
            homePage: AnyView(RemoteHomeView()),
            libraryPage: AnyView(RemoteLibraryView()),
            downloadsPage: AnyView(RemoteDownloadsView()), searchPage: AnyView(RemoteSearchView()),
            searchText: Bindable(search.search).text,
            hasSeerr: seerr.hasSeerr == true, hasTrakt: trakt.signedIn,
            hasLibraries: home.serverLibraries(visibility: browse.visibility).isOffered,
            hasLiveTV: !home.liveTVServers.isEmpty,
            libraryOrder: browse.sidebarOrder, hiddenLibraryRows: browse.hiddenSidebarRows,
            deviceButton: AnyView(HomeDeviceButton())
        ) {
            ShellAccessory { nowPlaying = NowPlayingDevice(id: $0) }
        }
        .modifier(MiniPlayerWatch(shown: $hasMiniPlayer))
        .sheet(item: Binding(get: { inspector ? nil : nowPlaying }, set: { if !showsInspector { nowPlaying = $0 } })) {
            device in
            RemoteNowPlayingView(deviceID: device.id)
        }
        .inspector(
            isPresented: Binding(
                get: { inspector && nowPlaying != nil }, set: { if inspector && !$0 { nowPlaying = nil } })
        ) {
            if let device = nowPlaying {
                RemoteNowPlayingView(deviceID: device.id, close: { nowPlaying = nil })
                    .inspectorColumnWidth(300)
                    // Another device's Now Playing (a link, the Live Activity) while open: a new view, as its device is kept in state.
                    .id(device.id)
            }
        }
        .onChange(of: inspector, initial: true) { showsInspector = inspector }
        .onChange(of: away.nowPlayingID, initial: true) { _, id in
            if let id {
                nowPlaying = NowPlayingDevice(id: id)
                away.nowPlayingID = nil
            }
        }
        .sheet(item: Binding(get: { away.item }, set: { away.item = $0 })) { item in
            // Routed as a tap in the app routes it: a collection to its grid, an episode to its show.
            NavigationStack {
                LibraryDestinationView(destination: .item(item)).toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(role: .close) { away.item = nil } }
                }
            }
            .titleZoomScope()
            .modifier(SignInAgain())
            .watchedFailureAlert(home)
        }
        // Through the alert that a title can't play too: the page came back over it and closed both.
        .onChange(of: playerCoverRequested || playback.problem != nil) { _, open in
            if open {
                (underPlayer, away.item) = (away.item, nil)
                if !inspector { nowPlaying = nil }
            } else if away.item == nil, underPlayer != nil {
                // A page a link opened is back under the player, at once, as a page opened in the app never left.
                var cut = Transaction()
                cut.disablesAnimations = true
                withTransaction(cut) { (away.item, underPlayer) = (underPlayer, nil) }
            }
        }
        .watchedFailureAlert(
            home,
            active: playback.player == nil && playback.preparing == nil
                && (inspector || nowPlaying == nil) && away.item == nil
        )
        // A Play sent to another device that went nowhere: said here, as an idle device has no Now Playing to say it.
        .alert(
            remote.playIssue?.title ?? "",
            isPresented: Binding(
                get: {
                    remote.playIssue != nil && remote.playIssue?.deviceID != remote.onScreen && playback.player == nil
                        && (inspector || nowPlaying == nil && remote.onScreen == nil) && away.item == nil
                },
                set: { if !$0 { remote.dismissPlayIssue() } })
        ) {
            if let retry = remote.queuedPlayRetry { Button("Try Again", action: retry) }
            Button(remote.queuedPlayRetry == nil ? "OK" : "Cancel", role: .cancel) {}
        } message: {
            Text(remote.playIssue?.message ?? "")
        }
        // Once when a move fails, not again when the issue clears; the player's Play On sheet leaves it to here.
        .touchHaptic(.error, trigger: playback.moveIssue) { _, new in new != nil && scenePhase == .active }
        // Said too: the line sits in the bar's accessory, where VoiceOver's focus never is.
        .onChange(of: playback.moveIssue) { _, issue in
            if let issue, scenePhase == .active { AccessibilityNotification.Announcement(issue).post() }
        }
        // A failed move is said for a while, not for the rest of the session: from when it can be read, as the iPhone
        // may be locked.
        .task(id: scenePhase == .active ? playback.moveIssue : nil) {
            guard scenePhase == .active, playback.moveIssue != nil else { return }
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            playback.clearMoveIssue()
        }
        .touchHaptic(.error, trigger: remote.directResponseFailures) { _, _ in scenePhase == .active }
        // A download the person starts, from a title, a tile or Download Seasons; never the keep rule's.
        .touchHaptic(.impact(weight: .light), trigger: downloads.started)
        // Mark as Watched or Unwatched, from a tile, a page or the remote: a soft tap as the check fades in.
        .touchHaptic(.impact(flexibility: .soft), trigger: home.watchedFeedback)
        .onChange(of: people) { _, _ in search.search.text = "" }
    }


}

struct NowPlayingDevice: Identifiable {
    let id: String
}

/// Reads what each report of a device that plays changes, apart from the shell: one comes every second or two, and with the
/// shell all its tabs were made anew.
private struct MiniPlayerWatch: ViewModifier {
    @Environment(RemoteModel.self) private var remote
    @Binding var shown: Bool

    func body(content: Content) -> some View {
        content.onChange(of: remote.hasMiniPlayer, initial: true) { shown = $1 }
    }
}

/// What stands over the tab bar, apart from the shell for the same reason.
private struct ShellAccessory: View {
    @Environment(RemoteModel.self) private var remote
    @Environment(TouchPlayback.self) private var playback
    let open: (String) -> Void

    var body: some View {
        if let issue = playback.moveIssue {
            Text(issue).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).padding(.horizontal)
        }
        if let (target, item) = remote.handoff {
            // The mini player's words: the show, then the device.
            HandoffCard(
                device: DeviceSheetPresentation.name(for: target, among: remote.targets),
                glyph: DestinationPresentation.glyph(for: target.kind),
                title: NowPlayingPresentation.titleLine(name: item.title, seriesName: item.representative.seriesName),
                open: { open(target.id) }
            ) { remote.choose(.phone, from: target) }
        } else {
            RemoteMiniPlayerView(open: open)
        }
    }
}

/// Home's device button: where Play plays, as its symbol (iphone, appletv), opening Play On to choose another.
private struct HomeDeviceButton: View {
    @Environment(RemoteModel.self) private var remote
    @Environment(\.phonePlayerCoverRequested) private var playerCoverRequested
    @State private var showing = false

    var body: some View {
        let idiom = DeviceIdiom.current
        let current = DestinationPresentation(destination: remote.destination, targets: remote.devices, idiom: idiom)
        let rows = remote.deviceRows(source: nil, idiom: idiom)
        Button(current.label, systemImage: current.glyph) { showing = true }
            .labelStyle(.iconOnly)
            .accessibilityLabel("Play On")
            .accessibilityValue(current.label)
            .touchOptions(isPresented: $showing) {
                DeviceSheetView(rows: rows,
                    select: { remote.select($0); showing = false }, close: { showing = false })
            }
            .onChange(of: playerCoverRequested) { _, open in if open { showing = false } }
    }
}

extension EnvironmentValues {
    @Entry var touchSearchFocusRequest = 0
    @Entry var touchSearchResultOpen: @MainActor (Bool) -> Void = { _ in }
}

/// The system dims the bar's symbols while a sheet is over them and gave only the chosen one its white back: the others
/// stayed grey until the next change of tab. Never dimmed, they keep one look. Set once, before the first bar is made.
@MainActor private enum TabBarLook {
    static let staysLit: Void = { UITabBar.appearance().tintAdjustmentMode = .normal }()
}

@MainActor @Observable final class TouchShellNavigation {
    var selectedTab: TouchNavigation
    var showingSettings: Bool
    var searchFocusRequest: Int

    init(tab: TouchNavigation = .home, showingSettings: Bool = false, searchFocusRequest: Int = 0) {
        selectedTab = tab
        self.showingSettings = showingSettings
        self.searchFocusRequest = searchFocusRequest
    }
}

struct TouchShell<Accessory: View>: View {
    let hasMiniPlayer: Bool
    /// Whose sign-ins the tabs show. Their stacks go by it: with only a tab's first page rebuilt, the film the last
    /// person had opened stayed over it.
    var people: [String] = []
    var person: FirstRunPerson? = nil
    var settingsPage: AnyView? = nil
    var homePage: AnyView? = nil
    var libraryPage: AnyView? = nil
    var downloadsPage: AnyView? = nil
    var searchPage: AnyView? = nil
    /// What the Search page's field holds, read to know whether anything is typed.
    var searchText: Binding<String>? = nil
    var hasSeerr = true
    var hasTrakt = false
    var hasLibraries = false
    var hasLiveTV = false
    var libraryOrder: [String] = []
    var hiddenLibraryRows: Set<String> = []
    var deviceButton: AnyView? = nil
    @State var navigation = TouchShellNavigation()
    @ViewBuilder var accessory: () -> Accessory
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.phonePlayerCoverRequested) private var playerCoverRequested
    @State private var libraryPath: [LibraryLink.Kind] = []
    /// Counts the Go menu's trips to Library: its stack starts again, or a title opened from a list stayed over it.
    @State private var libraryStack = 0
    @State private var searchResultOpen = false
    @State private var foldedSearch = FoldedSearch()
    @AppStorage(Preferences.Key.showSpotlight.rawValue) private var showSpotlight = Preferences.Default.showSpotlight
    /// Home cross-fades from one person to the next, so its stack starts again only when a page covers it.
    @State private var homeInView = true
    @State private var homeStack = 0
    /// The iPad's tab bar stands at the top, and Home's stack comes in a turn after it. Built together right after the
    /// first sign-in, the device button and the face hung 64 pt under the bar until another tab was opened (iPadOS 27.2,
    /// 2026-12-24).
    @State private var barStands = UIDevice.current.userInterfaceIdiom != .pad
    /// A Play sent to another device from any page but Home's own shelves (Home shows its own).
    @State private var playNotices = PlayNotices()
    @State private var refresh = PageRefresh()
    @Environment(TouchDownloads.self) private var downloads: TouchDownloads?

    private var wide: Bool { PadLayout.wide(width) }
    private var libraryRows: [LibraryLink.Kind] {
        LibraryLink.Group.allCases.flatMap {
            $0.rows(
                hasSeerr: hasSeerr, hasTrakt: hasTrakt, hasLibraries: hasLibraries, hasLiveTV: hasLiveTV,
                order: libraryOrder, hidden: hiddenLibraryRows)
        }
    }

    @ViewBuilder var body: some View {
        let _ = TabBarLook.staysLit
        Group {
            if #available(iOS 26.1, *) {
                tabs.tabViewBottomAccessory(isEnabled: hasMiniPlayer) { miniPlayer }
            } else if hasMiniPlayer {
                tabs.tabViewBottomAccessory { miniPlayer }
            } else {
                tabs
            }
        }
        .environment(refresh)
        .preferredColorScheme(.dark)
        .background {
            // Nothing behind the full-screen player answers a key.
            if UIDevice.current.userInterfaceIdiom != .pad, !playerCoverRequested {
                HStack {
                    Button("Search") { openSearchFromKeyboard() }.keyboardShortcut("f")
                    Button("Settings") { navigation.showingSettings = true }.keyboardShortcut(",")
                }
                .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .focusedSceneValue(\.touchNavigation, playerCoverRequested ? nil : TouchNavigationCommands(
            destinations: TouchNavigation.goDestinations(library: libraryRows),
            go: select, search: openSearchFromKeyboard, settings: settingsPage == nil ? nil : { navigation.showingSettings = true },
            refresh: refresh.pages.isEmpty ? nil : { refresh.asks += 1 }))
        .onChange(of: libraryRows) { _, kinds in
            if let kind = libraryPath.first, !kinds.contains(kind) { libraryPath = [] }
        }
        .onChange(of: people) {
            libraryPath = []
            // "Added to …" for a playlist that was still being made: only its own person reads the name.
            playNotices = PlayNotices()
            if !homeInView { homeStack += 1 }
        }
        .task { barStands = true }
        .sheet(isPresented: $navigation.showingSettings) {
            NavigationStack {
                settingsPage.toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(role: .close) { navigation.showingSettings = false } }
                }
            }
            .presentationSizing(.form)
        }
        .onChange(of: playerCoverRequested) { _, open in if open { navigation.showingSettings = false } }
    }

    /// The bar's height is the system's own, whatever the text size: past this one its two lines were cut.
    private var miniPlayer: some View { accessory().dynamicTypeSize(...DynamicTypeSize.xLarge) }

    private func openSearchFromKeyboard() {
        navigation.selectedTab = .search
        navigation.searchFocusRequest += 1
    }

    private func select(_ destination: TouchNavigation.Destination) {
        switch destination {
        case .libraryRow(let kind):
            libraryPath = [kind]
            libraryStack += 1
            navigation.selectedTab = .library
        case .tab(let tab):
            if tab == .library {
                libraryPath = []
                libraryStack += 1
            }
            navigation.selectedTab = tab
        }
    }

    private var tabs: some View {
        tabView
            // Every page's top fades alike under the clock and the buttons. Said outright: beside the iPad's top tab bar
            // no edge was drawn.
            .scrollEdgeEffectStyle(.soft, for: .top)
            .overlay { FoldedSearchField(search: foldedSearch) { navigation.selectedTab = .search } }
            .onChange(of: !hasMiniPlayer && Self.isPhone, initial: true) { foldedSearch.allowed = $1 }
            .onChange(of: navigation.selectedTab == .search, initial: true) { foldedSearch.isOnSearch = $1 }
    }

    private var tabView: some View {
        TabView(selection: $navigation.selectedTab) {
            Tab("Home", systemImage: "house", value: TouchNavigation.home) {
                // Home's hero runs under the bar, so its title only names the way back. Without the spotlight Home has
                // its title, as the other tabs do.
                if barStands {
                    withNotices(TouchNavigation.home, NavigationStack {
                        (homePage ?? AnyView(Text("Home"))).navigationTitle("Home").navigationBarTitleDisplayMode(showSpotlight ? .inline : .automatic).toolbar(removing: showSpotlight ? .title : nil)
                            .onAppear { homeInView = true }.onDisappear { homeInView = false }
                            .toolbar {
                                // The device button in the bar's own glass, then the face outside it, bare, as Music's.
                                if let deviceButton {
                                    ToolbarItem(placement: .topBarTrailing) { deviceButton }
                                }
                                if let person, settingsPage != nil {
                                    if !wide, deviceButton != nil { ToolbarSpacer(.fixed, placement: .topBarTrailing) }
                                    let item = ToolbarItem(placement: .topBarTrailing) { avatar(person).fixedSize() }
                                        .sharedBackgroundVisibility(.hidden)
                                    if #available(iOS 27.0, *) { item.visibilityPriority(.high) }
                                    else { item }
                                }
                            }
                    }.id(homeStack))
                    .titleZoomScope()
                }
            }

            Tab("Library", systemImage: "square.stack", value: TouchNavigation.library) {
                withNotices(TouchNavigation.library, NavigationStack(path: $libraryPath) {
                    (libraryPage ?? AnyView(Text("Library"))).navigationTitle("Library")
                }.id(people).id(libraryStack))
                .titleZoomScope()
            }

            Tab("Downloads", systemImage: "arrow.down.circle", value: TouchNavigation.downloads) {
                withNotices(TouchNavigation.downloads, NavigationStack { downloadsPage ?? AnyView(Text("Downloads").navigationTitle("Downloads")) }.id(people))
            }

            // The pinned system Search tab leads to the page's search field.
            Tab("Search", systemImage: "magnifyingglass", value: TouchNavigation.search, role: Self.searchRole) {
                withNotices(TouchNavigation.search, NavigationStack { searchPage ?? AnyView(Text("Search")) })
                    .titleZoomScope()
                    .environment(\.touchSearchFocusRequest, navigation.searchFocusRequest)
                    .environment(\.touchSearchResultOpen, { searchResultOpen = $0 })
            }
        }
        // Keep activation on the Search page: tabViewSearchActivation(.searchTabSelection) cleared the field and
        // query and deselected Search when pushing a result, even in a plain stack.
        // Fixed system tabs at every width (owner, 2026-12-16).
        .tabViewStyle(.tabBarOnly)
        // Choosing Search on iPhone with nothing typed and no result open is to type: the keyboard comes with it. On iPad,
        // visiting Search leaves the software keyboard out of the way.
        .onChange(of: navigation.selectedTab) { _, tab in
            if tab == .search, Self.isPhone, !searchResultOpen, (searchText?.wrappedValue ?? "").isEmpty {
                navigation.searchFocusRequest += 1
            }
        }
        .onChange(of: downloads?.removedWatched) { _, item in if let item { playNotices.show(PlayNotice(removed: item)) } }
        // A scroll down folds the bar and brings the mini player inline with it, as Music does.
        .tabBarMinimizeBehavior(.onScrollDown)
    }

    private static var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    /// On iPhone Search stands apart from the tabs (owner, 2026-12-23). iOS 27 counts a search tab among them unless it is
    /// the prominent one, which in the iPad's top bar would be a word in place of its symbol.
    private static var searchRole: TabRole {
        if #available(iOS 27.0, *), isPhone { .prominent } else { .search }
    }

    /// Every page's "Playing on …", over the tab in view.
    private func withNotices(_ tab: TouchNavigation, _ content: some View) -> some View {
        content
            .background(FoldedSearchProbe(search: foldedSearch))
            .modifier(PlayNoticeOverlay(notice: Bindable(playNotices).notice, shown: navigation.selectedTab == tab))
            .environment(\.playNotices, playNotices)
    }

    /// Home's last bar item, as Music's and the App Store's: the person's face, bare, opening Settings and Switch User.
    /// Opening a sheet is navigation, so it doesn't buzz.
    private func avatar(_ person: FirstRunPerson) -> some View {
        Button { navigation.showingSettings = true } label: {
            TouchProfileFace(person: person, size: 44, owner: nil).contentShape(.circle)
        }
        .buttonStyle(.plain)
        // The bar sets a bare item 4 pt further in than a button in glass: pulled out, the face ends where every other
        // page's last button does.
        .padding(.horizontal, -4)
        .accessibilityLabel("Settings").accessibilityValue(person.name)
    }
}
#endif
