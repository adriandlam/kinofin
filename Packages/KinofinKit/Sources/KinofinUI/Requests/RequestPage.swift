import KinofinKit
import KinofinModels
import SwiftUI

/// A title not in the library (boards `Request`, `Request-Downloading`): the movie page's layout from Seerr's data.
/// Request opens its choices, the qualities Seerr has (`RequestChoices`); once asked for, it reads Requested and the
/// download's line and bar sit under the actions.
struct RequestPage: View {
    let model: RequestPageModel
    @Environment(LibraryModel.self) private var library
    @Environment(\.openURL) private var openURL
    @Environment(\.appearsActive) private var appearsActive
    /// Request's choices are open.
    @State private var choosing = false
    @State private var confirmingCancel = false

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
                    if let failure = model.loadFailure { DownLine(text: failure.message) { await model.load() } }
                    StatusLine(title: title)
                        .animation(Motion.easeOut(Motion.fade), value: title.status)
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

    @ViewBuilder private var requestButton: some View {
        if model.failed {
            EmptyView()
        } else if model.canRequest {
            Button { Task { choosing = await library.beginRequest(model) } } label: {
                HStack(spacing: 5) { Image(systemName: "plus"); Text("Request") }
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
            .opacity(model.requesting ? 0.5 : 1)
            .disabled(model.requesting)
            .help("Choose what to request")
            .popover(isPresented: $choosing, arrowEdge: .bottom) {
                RequestChoices(model: model) { pick in Task { await library.askForRequest(model, pick: pick) } }
            }
            .transition(.opacity)
        } else {
            // A status on glass, the tile's green check and grey word at the page's size: not a button, so it
            // neither dims as a disabled one nor answers the pointer.
            HStack(spacing: 6) {
                Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.green)
                Text("Requested").foregroundStyle(Palette.onMediaSecondary)
            }
            .font(.system(size: 14, weight: .medium))
            .padding(.horizontal, 20)
            .frame(height: 36)
            .glassEffect(.regular, in: .capsule)
            .accessibilityElement(children: .combine)
            .transition(.opacity)
        }
    }

    private var menu: some View {
        Menu {
            if let url = model.seerrURL { Button("Open in Seerr") { openURL(url) } }
            if model.canCancel {
                Divider()
                Button("Cancel Request", role: .destructive) { confirmingCancel = true }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(GlassCapsuleStyle(circle: true))
        .help("More")
        .accessibilityLabel("More")
        .confirms($confirmingCancel, words: .cancelRequest(model.title.title), cancel: "Keep Request") {
            Task { await library.cancelRequest(model) }
        }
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

/// Under the actions once asked for: what's happening on the left, when it's ready on the right, and the download's
/// accent bar (the watch bar's twin).
struct StatusLine: View {
    let title: SeerrTitle

    var body: some View {
        if let label = Self.label(title.status) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(label).fontWeight(.semibold).foregroundStyle(Palette.onMedia)
                    Spacer(minLength: 12)
                    let line = RequestsRules.line(title)
                    if line != label { Text(line).monospacedDigit().foregroundStyle(Palette.onMediaSecondary) }
                }
                .font(.system(size: 13))
                if let bar = RequestsRules.bar(title) {
                    ProgressBar(fraction: bar, fill: .accentColor, spoken: "downloaded")
                }
            }
            .frame(width: 300)
            .padding(.top, 16)
            .transition(.opacity)
        }
    }

    static func label(_ status: SeerrStatus) -> String? { RequestRules.statusLabel(status) }
}
