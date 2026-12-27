#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

struct DownloadStorageWarning {
    let storage: DownloadRules.Storage
    let copy: DownloadRules.Copy
    let smaller: () -> Void

    var message: String { storage.tooLittle(for: copy) }
}

extension View {
    func downloadStorageAlert(_ warning: Binding<DownloadStorageWarning?>) -> some View {
        alert(warning.wrappedValue?.storage.short ?? DownloadRules.notEnoughStorage.text, item: warning) { warning in
            if warning.copy == .original && warning.storage.offersSmaller {
                Button("Download Smaller", action: warning.smaller)
            }
            // "Cancel" once it offers an action; "OK" only while it just informs (guidelines, alerts).
            Button(warning.copy == .original && warning.storage.offersSmaller ? "Cancel" : "OK", role: .cancel) {}
        } message: { warning in
            Text(warning.message)
        }
    }
}

extension TouchDownloads {
    /// `asked`: the servers as they were at the tap. A season's list can be on its way longer than Switch User takes,
    /// and what the last person asked for came to the next one's downloads: it is dropped without a word.
    /// `away`: `add`'s.
    func startChecked(_ items: [BaseItem], serverID: String, asked: [SignedInServer], source: MediaSource? = nil,
        override: DownloadRules.Copy? = nil, seasonBatchTitle: String? = nil, away: Bool = false,
        warning: Binding<DownloadStorageWarning?>) {
        guard servers.hasSamePerson(as: asked, on: serverID) else {
            issue = nil
            return
        }
        let copy = override ?? quality
        let storage = storage(items: items, serverID: serverID, source: source)
        guard storage.fits(copy) else {
            warning.wrappedValue = DownloadStorageWarning(storage: storage, copy: copy, smaller: {
                self.startChecked(items, serverID: serverID, asked: asked, source: source,
                    override: .smaller, seasonBatchTitle: seasonBatchTitle, away: away, warning: warning)
            })
            return
        }
        // As they show, with what was changed here since their page came: a heart given just before was gone offline.
        add(
            items: items.map { projectWatched($0, serverID) }, serverID: serverID, copy: copy, source: source,
            seasonBatchTitle: seasonBatchTitle, away: away)
        if issue == nil { started += 1 }
    }
}

struct TitleDownloadButton: View {
    let symbolSize: CGFloat
    let storage: DownloadRules.Storage?
    let loading: Bool
    let start: (DownloadRules.Copy?) -> Void
    /// On several servers: a tap asks which, the best copy first.
    var serverChoices: (DownloadRules.Copy) -> [DownloadRules.ServerChoice] = { _ in [] }
    var startFrom: (DownloadRules.ServerChoice, DownloadRules.Copy) -> Void = { _, _ in }

    var body: some View {
        let servers = serverChoices(.original)
        Group {
            if !servers.isEmpty {
                // A menu, not a sheet: a few short rows, chosen and gone (guidelines, menus).
                Menu {
                    // Each copy at full quality, then one Smaller row: a 720p conversion is the same from any
                    // server. No Quality picker: its check read as something already downloaded (owner, 2026-12-12).
                    Section("Download From") {
                        ForEach(servers) { server in
                            Button { startFrom(server, .original) } label: {
                                Text(server.caption.parts.first ?? server.name)
                                Text(([server.name] + server.caption.parts.dropFirst()).joined(separator: ", "))
                            }
                        }
                    }
                    if let smaller = serverChoices(.smaller).first {
                        Section {
                            Button { startFrom(smaller, .smaller) } label: {
                                Text("Smaller")
                                Text(smaller.caption.text)
                            }
                        }
                    }
                } label: {
                    glyph
                }
                .menuOrder(.fixed)
            } else if let storage, storage.hasSmaller {
                Menu {
                    ForEach(DownloadRules.Copy.allCases, id: \.self) { copy in
                        Button { start(copy) } label: {
                            Text(copy.rawValue)
                            if let subtitle = subtitle(copy) { Text(subtitle) }
                        }
                        .disabled(!storage.fits(copy))
                    }
                } label: {
                    glyph
                } primaryAction: {
                    start(nil)
                }
                .menuOrder(.fixed)
                .holdHaptic()
            } else {
                Button { start(nil) } label: { glyph }
            }
        }
        .menuIndicator(.hidden)
        .disabled(loading)
        .accessibilityLabel(loading ? "Starting Download" : "Download")
    }

    /// Smaller says what it gives up, then its size, as Download From's Smaller row.
    func subtitle(_ copy: DownloadRules.Copy) -> String? {
        guard let storage else { return nil }
        guard storage.fits(copy) else { return storage.short }
        return CaptionFacts([copy == .smaller ? DownloadRules.smallerSummary : nil, storage.bytes(copy).map(DownloadManifest.size)]).text
    }

    private var glyph: some View {
        TitleDownloadLabel(size: symbolSize)
    }
}

extension EnvironmentValues {
    /// Where the title page's download stands, for whichever control is its button at the moment.
    @Entry var titleDownloadPhase: TitleDownloadGlyph.Phase = .idle
}

/// The download glyph as a control's own label: inside the glass, as the heart's is. Laid over or under the glass, the
/// glass frosted it grey.
struct TitleDownloadLabel: View {
    let size: CGFloat
    @Environment(\.titleDownloadPhase) private var phase
    var body: some View { TitleDownloadGlyph(state: phase, size: size).contentShape(.rect) }
}

struct TitleDownloadGlyph: View {
    enum Phase: Equatable {
        case idle, keeping, waiting, progress(Double, paused: Bool), outOfSpace(Double), downloaded
    }

    let state: Phase
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingDone: Bool
    @State private var completions = 0

    init(state: Phase, size: CGFloat) {
        self.state = state
        self.size = size
        _showingDone = State(initialValue: state == .downloaded)
    }

    private var idle: Bool { state == .idle || state == .keeping }
    private var downloaded: Bool { state == .downloaded }
    private var done: Bool { downloaded && showingDone }
    private var progress: Double {
        switch state {
        case .progress(let fraction, _), .outOfSpace(let fraction): fraction
        default: downloaded ? 1 : 0
        }
    }
    private var outOfSpace: Bool { if case .outOfSpace = state { true } else { false } }
    private var paused: Bool {
        if case .progress(_, let paused) = state { return paused }
        return false
    }

    var body: some View {
        let motion = reduceMotion ? TouchMotion.easeOut(0.2) : TouchMotion.downloadMorph
        ZStack {
            Image(systemName: state == .keeping ? "arrow.down.circle.fill" : "arrow.down.circle")
                .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                .scaleEffect(idle || reduceMotion ? 1 : 0.55)
                .opacity(idle ? 1 : 0)
                .animation(motion, value: state == .keeping)
            // Empty while it runs, as a tap here opens a menu where Downloads' ring pauses; paused, the arrow Downloads draws.
            DownloadProgressRing(progress: progress, stopped: paused || outOfSpace ? true : nil, outOfSpace: outOfSpace, indeterminate: state == .waiting)
                .frame(width: size * 0.85, height: size * 0.85)
                .animation(motion, value: paused)
                .animation(reduceMotion ? nil : .linear(duration: 0.3), value: progress)
                .scaleEffect(done && !reduceMotion ? 0.8 : 1)
                .opacity(idle || done ? 0 : 1)
            // The Mac's mark for a finished download. A tick means watched (owner, 2026-12-22: the same icon as the Mac's).
            Image(systemName: "arrow.down.circle.fill")
                .symbolEffect(.bounce, options: .nonRepeating, value: completions)
                .symbolEffectsRemoved(reduceMotion)
                .scaleEffect(done || reduceMotion ? 1 : 0.8)
                .opacity(done ? 1 : 0)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .animation(motion, value: idle)
        .animation(motion, value: done)
        .task(id: downloaded) {
            guard downloaded else { showingDone = false; return }
            guard !showingDone else { return }
            if !reduceMotion {
                // Let the last linear fill reach twelve o'clock before taking away the ring.
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                completions += 1
            }
            showingDone = true
        }
    }
}

/// A server in Download Seasons, and the show's seasons on it.
struct DownloadSeasonServer: Identifiable {
    let id: String
    let name: String
    let picks: [DownloadRules.SeasonPick]
}

/// Download Seasons: Request Seasons' list, each season with its episode count, one already downloaded greyed and
/// marked so. Download starts every chosen season in Settings' quality; a total that can't fit says so here.
struct DownloadSeasonsSheet: View {
    /// The one the title downloads from first.
    let servers: [DownloadSeasonServer]
    /// The season on the page.
    let season: Int?
    /// Nil once started; else why not, and the list stays open.
    let download: @MainActor ([Int], String, Binding<DownloadStorageWarning?>) async -> String?
    @State private var serverID: String?
    @State private var warning: DownloadStorageWarning?
    /// Why nothing started (the server didn't answer, nothing was left, it couldn't be saved): the buzz alone didn't say.
    @State private var problem: String?
    @Environment(TouchDownloads.self) private var downloads: TouchDownloads?
    @Environment(\.dismiss) private var dismiss

    /// The one chosen; else the first that has the season on the page.
    private var server: DownloadSeasonServer? {
        servers.first { $0.id == serverID } ?? servers.first { $0.picks.contains { $0.number == season } } ?? servers.first
    }

    var body: some View {
        let picks = server?.picks ?? []
        SeasonSelectionSheet(title: "Seasons", action: "Download",
            rows: picks.map { SeasonSelectionRow(number: $0.number, title: $0.title, note: $0.detail, open: !$0.downloaded) },
            start: DownloadRules.startingSeasons(picks, page: season),
            send: { seasons in
                guard let server else { return false }
                // Download Smaller from the alert starts them and closes the list too.
                let found = await download(seasons, server.id, Binding(get: { warning }, set: { new in
                    warning = new.map { found in
                        DownloadStorageWarning(storage: found.storage, copy: found.copy, smaller: { found.smaller(); dismiss() })
                    }
                }))
                // The storage alert says its own.
                if let found, warning == nil { problem = found }
                return found == nil
            }) {
            if servers.count > 1, let server {
                Section {
                    Picker("Server", selection: Binding(get: { server.id }, set: { serverID = $0 })) {
                        ForEach(servers) { Text($0.name).tag($0.id) }
                    }
                }
            }
        }
        .downloadStorageAlert($warning)
        .alert(problem != nil && problem == downloads?.issue ? downloads?.issueTitle ?? "" : TouchDownloads.cantStart, isPresented: Binding(presence: $problem)) {
            Button("OK", role: .cancel) {}
        } message: { Text(problem ?? "") }
    }
}

struct DownloadSeasonChoice: Identifiable {
    let id: String
    let name: String
    let disabled: Bool
}

struct TitleSeasonDownloadMenu: View {
    let season: Int?
    let seasonServers: [DownloadSeasonChoice]
    let keepServers: [DownloadSeasonChoice]
    let nextCount: Int
    let keeping: (String) -> Int
    let download: (String) -> Void
    let keep: (String, Bool) -> Void
    /// Every episode of the season is already here or on its way (`TitlePageModel.holdsAll`).
    var seasonHeld = false
    /// Download Seasons…'s lists, and what its Download does: nothing to choose among for a show of one season.
    var seasonLists: [DownloadSeasonServer] = []
    var downloadSeasons: @MainActor ([Int], String, Binding<DownloadStorageWarning?>) async -> String? = { _, _, _ in DownloadRules.checkConnection }
    /// Set by the page that shows the menu: opens the list.
    var chooseSeasons: (() -> Void)? = nil

    func choosing(_ open: @escaping () -> Void) -> Self {
        var menu = self
        menu.chooseSeasons = open
        return menu
    }

    /// The list's height in an iPad popover: the bar, Server, All Seasons and each season, and the gaps round the sections.
    var listHeight: CGFloat {
        let (seasons, server) = (seasonLists.map(\.picks.count).max() ?? 0, seasonLists.count > 1 ? 1 : 0)
        return min(460 + CGFloat(server) * 76, 56 + CGFloat(seasons + 1 + server) * 52 + CGFloat(3 + server) * 24)
    }

    var body: some View {
        if DownloadRules.offersSeasonPicks(seasonLists.map(\.picks)), let chooseSeasons {
            Button("Download Seasons…", action: chooseSeasons)
                .disabled(seasonLists.allSatisfy { $0.picks.allSatisfy(\.downloaded) })
        } else if let season, season != EpisodesPresentation.unknownSeason {
            // Unknown Season's episodes are downloaded one at a time, each from its own menu.
            let title = DownloadRules.seasonTitle(season)
            if seasonHeld {
                // Say so, not a greyed offer. Greyed is a season no server has answered for.
                // A switch, as Keep Next below it: the system's own check marks share a column.
                Toggle(DownloadRules.seasonInDownloads(season), isOn: .constant(true)).disabled(true)
            } else if seasonServers.count > 1 {
                Menu(title) {
                    ForEach(seasonServers) { server in
                        Button(server.name) { download(server.id) }.disabled(server.disabled)
                    }
                }
                .disabled(seasonServers.allSatisfy(\.disabled))
            } else {
                Button(title) { if let server = seasonServers.first { download(server.id) } }
                    .disabled(seasonServers.first?.disabled ?? true)
            }
        }
        // This show's own count once it keeps some; Settings' number until then.
        let kept = keepServers.lazy.map { keeping($0.id) }.first { $0 > 0 }
        let title = DownloadRules.keepMenuTitle(kept ?? nextCount)
        if keepServers.count > 1 {
            Menu(title) {
                ForEach(keepServers) { server in
                    toggle(server.name, server: server)
                }
            }
        } else {
            toggle(title, server: keepServers.first)
        }
    }

    private func toggle(_ title: String, server: DownloadSeasonChoice?) -> some View {
        Toggle(title, isOn: Binding(get: { server.map { keeping($0.id) > 0 } ?? false }, set: { enabled in
            if let server { keep(server.id, enabled) }
        }))
        .disabled(server == nil)
    }
}
#endif
