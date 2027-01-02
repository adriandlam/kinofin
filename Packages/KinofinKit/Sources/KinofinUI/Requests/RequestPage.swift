import KinofinKit
import KinofinModels
import SwiftUI

/// A title not in the library (board `Request`): the movie page's layout from Seerr's data. Request opens its choices,
/// the qualities Seerr has (`RequestChoices`); once asked for, its status stands there.
struct RequestPage: View {
    let model: RequestPageModel
    @Environment(LibraryModel.self) private var library
    @Environment(\.openURL) private var openURL
    @Environment(\.appearsActive) private var appearsActive
    /// Request's choices are open.
    @State private var choosing = false
    /// A click waits for Seerr's choices, or for the title to be found in the library.
    @State private var waiting = false
    @State private var confirmingCancel = false

    /// The iPhone's words for the status.
    private var values: RequestPagePresentation {
        RequestPagePresentation(title: model.title, choices: [], options: nil, canRequest: model.canRequest)
    }

    var body: some View {
        let title = model.title
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                DetailHero(name: title.title, backdropURL: title.backdropURL, heightShare: 0.62) {
                    if let tagline = title.tagline {
                        Text(tagline).font(.system(size: 15, weight: .medium))
                    }
                    facts(title)
                    HStack(spacing: 8) {
                        requestButton
                        if let trailer = title.trailerURL {
                            Button("Trailer") { openURL(trailer) }.buttonStyle(GlassCapsuleStyle())
                        }
                        menu
                    }
                    .padding(.top, 12)
                    .animation(Motion.easeOut(Motion.fade), value: values.status?.headline)
                    // On the row: the status that asked is gone once the answer is yes.
                    .confirms($confirmingCancel, words: .cancelRequest(title.title), cancel: "Keep Request") {
                        Task { await library.cancelRequest(model) }
                    }
                    if let failure = model.loadFailure { DownLine(text: failure.message) { await model.load() } }
                    // Request stands there again, and nothing else says why.
                    if title.status == .declined {
                        Text("Declined").font(.system(size: 13, weight: .semibold)).padding(.top, 16)
                    }
                }
                about(title).padding(.horizontal, 40)
                cast(title)
            }
            .padding(.bottom, 40)
            .pageScrolling()
        }
        .ignoresSafeArea(edges: .top)
        .background(Palette.window)
        .task { await model.load() }
        .task(id: appearsActive) { if appearsActive { await model.follow() } }
        .navigationTitle(title.title)
        .toolbar(removing: .title)
    }

    /// "Science Fiction, 2026, 2 hr 37 min", then its ratings, as a library title's are: the Tomatometer once Trakt or
    /// Seerr gives it, TMDB's score and the person's own.
    private func facts(_ title: SeerrTitle) -> some View {
        let trakt = library.trakt.scores(TraktRules.title(title))
        let runtime = title.runtime.flatMap { $0 > 0 ? EpisodeLabels.runtime(ticks: Int64($0) * 600_000_000) : nil }
        return FactLines(
            line: MetadataLine([title.genres.first, title.year.map(String.init), runtime], rating: title.ageRating),
            critics: CriticsRules.score(trakt: trakt, seerr: title.criticsScore),
            star: AudienceStar(score: title.rating, help: "Community rating from TMDB", trakt: trakt?.trakt),
            mine: library.trakt.rating(TraktRules.title(title)))
    }

    /// Request until it is asked for and Seerr has said yes, then how far it is: a click on that opens what can be done
    /// about it, as on the iPhone (owner, 2027-01-01).
    private var requestButton: some View {
        let busy = waiting || model.requesting
        return Group {
            if let status = values.status {
                Menu {
                    RequestStatusRows(
                        model: model, amount: values.amount, open: { wait { await library.openSeerr(model.title) } },
                        request: ask, cancel: { confirmingCancel = true })
                } label: {
                    HStack(spacing: 6) {
                        if let bar = status.bar, !busy {
                            DownloadRing(fraction: max(0.04, bar), size: 13)
                        } else {
                            PendingIcon(systemName: values.statusSymbol, pending: busy)
                                .font(.system(size: 12, weight: .semibold))
                                // VoiceOver takes a checkmark to mean that the button is selected.
                                .accessibilityHidden(true)
                        }
                        Text(status.headline)
                        // As Resume has its time left.
                        if let detail = status.detail {
                            Text(detail).fontWeight(.regular).opacity(0.7).monospacedDigit()
                        }
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                    }
                    .frame(minWidth: Self.width)
                }
                .menuIndicator(.hidden)
                .menuStyle(.button)
                .buttonStyle(GlassCapsuleStyle())
                .fixedSize()
                .accessibilityLabel(status.headline)
                .accessibilityValue(status.detail ?? "")
                .transition(.opacity)
            } else if !model.failed {
                Button(action: ask) {
                    HStack(spacing: 5) {
                        PendingIcon(systemName: "plus", pending: busy, onWhite: true)
                        Text("Request")
                    }
                    .frame(minWidth: Self.width)
                    .padding(.horizontal, 20).frame(height: 36)
                    .modifier(HalfHover())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
                .fixedSize()
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Palette.buttonPrimaryLabel)
                .background(Palette.buttonPrimary, in: .capsule)
                .clipShape(.capsule)
                .help("Choose what to request")
                .transition(.opacity)
            }
        }
        .popover(isPresented: $choosing, arrowEdge: .bottom) {
            RequestChoices(model: model) { pick in Task { await library.askForRequest(model, pick: pick) } }
        }
    }

    /// Room for Requested, so Trailer and More hold still as Request turns into it.
    private static let width: CGFloat = 108

    private func ask() { wait { choosing = await library.beginRequest(model) } }

    /// The menu an entry was chosen in has closed: the button it came from shows that it is at work.
    private func wait(_ action: @escaping () async -> Void) {
        guard !waiting, !model.requesting else { return }
        waiting = true
        Task.immediate {
            await action()
            waiting = false
        }
    }

    private var menu: some View {
        Menu {
            RequestMoreRows(model: model)
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(GlassCapsuleStyle(circle: true))
        .help("More")
        .accessibilityLabel("More")
    }

    private func about(_ title: SeerrTitle) -> some View {
        HStack(alignment: .top, spacing: 48) {
            VStack(alignment: .leading, spacing: 8) {
                if let overview = title.overview, !overview.isEmpty {
                    Text(overview).font(.system(size: 13)).lineSpacing(6).fixedSize(horizontal: false, vertical: true)
                }
                if !title.directors.isEmpty {
                    Text("Directed by \(title.directors.formatted(.list(type: .and)))").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            // The hero's measure: wider, a line ran past a hundred characters. In a narrow window the facts give
            // way too, so the overview isn't squeezed to a third of the row.
            .frame(maxWidth: 560, alignment: .leading)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                ForEach(RequestPagePresentation.information(title)) { fact in
                    GridRow {
                        Text(fact.label).foregroundStyle(.secondary)
                        Text(fact.value)
                    }
                }
            }
            .font(.system(size: 12))
            .frame(minWidth: 200, maxWidth: 360, alignment: .leading)
        }
    }

    /// TMDB's cast, as a library title's: they aren't in the library, so a face opens nothing.
    @ViewBuilder private func cast(_ title: SeerrTitle) -> some View {
        if !title.cast.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Cast").font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader).padding(.horizontal, 40)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(title.cast) { person in
                            FaceTile(name: person.name, detail: person.role ?? "", hasFace: person.photoURL != nil, opens: false) {
                                RemoteArt(url: person.photoURL, symbolSize: 0)
                            }
                        }
                    }
                    .scrollTargetLayout()
                }
                .contentMargins(.horizontal, 40, for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
                .pagingArrows(artHeight: FaceTile<RemoteArt>.size)
                .scrollClipDisabled()
            }
            .transition(.opacity.animation(Motion.easeOut(Motion.fade)))
        }
    }
}

/// What … opens: Trakt's Watchlist and Rate, as on the iPhone, then Seerr's page.
struct RequestMoreRows: View {
    let model: RequestPageModel
    @Environment(LibraryModel.self) private var library

    var body: some View {
        let title = TraktRules.title(model.title)
        let entries = TraktRules.requestEntries(watchlisted: library.trakt.onWatchlist(title))
        ForEach(entries, id: \.self) { entry in
            if entry == .rateOnTrakt {
                RatingMenu(ratings: ItemMenu.ratings(title, library: library))
            } else {
                Button(ItemMenuRule.title(entry)) {
                    Task { await library.setTraktWatchlist(title, entry == .addToWatchlist) }
                }
            }
        }
        if !entries.isEmpty { Divider() }
        OpenInSeerr(model: model)
    }
}

/// What a click on a request's status opens: the iPhone's entries, in its order.
struct RequestStatusRows: View {
    let model: RequestPageModel
    /// How much of it has come, over the entries: "2.3 of 7.8 GB".
    var amount: String?
    let open: () -> Void
    let request: () -> Void
    let cancel: () -> Void

    var body: some View {
        if let amount { Section(amount) { entries } } else { entries }
        if model.canCancel {
            Divider()
            Button("Cancel Request", role: .destructive, action: cancel)
        }
    }

    @ViewBuilder private var entries: some View {
        if SeerrInLibrary.looks(model.title) {
            Button(RequestPagePresentation.way(to: model.title).title, action: open)
        }
        // Beside one asked for already it says which: 4K after 1080p.
        if model.canRequest {
            let quality = model.asksSeasons ? nil : model.directQuality
            Button(quality.map { "Request in \($0.title)" } ?? "Request…", action: request)
        }
        OpenInSeerr(model: model)
    }
}

private struct OpenInSeerr: View {
    let model: RequestPageModel
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let url = model.seerrURL { Button("Open in Seerr") { openURL(url) } }
    }
}
