import KinofinKit
import KinofinModels
import SwiftUI

/// Requests (board `Requests`): All | Movies | TV Shows on the title line, then Downloading, Waiting, Coming Soon and
/// Ready to Watch, each only when it has something.
struct RequestsView: View {
    @Bindable var model: SeerrModel
    @State private var shownFilter: RequestsFilter?
    private let columns = [GridItem(.adaptive(minimum: RequestTile.width, maximum: RequestTile.width), spacing: 16, alignment: .top)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // As the library grids' filter: on the title's line, on glass (owner, 2026-12-05).
                HStack {
                    Text("Requests").font(.system(size: 26, weight: .bold)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    PageTabs(
                        selection: echoed($model.requestsFilter, shown: $shownFilter),
                        tabs: RequestsFilter.allCases.map { ($0, $0.title) })
                }
                .frame(height: 52)
                VStack(alignment: .leading, spacing: 32) { content }
            }
            .padding(.horizontal, 40)
            .padding(.top, 4)
            .padding(.bottom, 40)
            // The filter cuts at once, as the library grids' does: animated, every poster slid to its new place.
            .pageScrolling()
        }
        .background(Palette.window)
        // Again once Settings has connected another account: the list went with the last one.
        .task(id: model.accountID) { await model.loadRequests() }
    }

    @ViewBuilder private var content: some View {
        let rows = RequestsRules.sections(model.shownRequests, filter: model.requestsFilter)
        switch model.requestsReach {
        case .loading:
            ProgressView().centeredInPage(taken: Self.taken)
        case .down, .notSetUp:
            SeerrUnavailable(failure: model.requestsRefused) { await model.loadRequests() }
                .centeredInPage(taken: Self.taken)
        case .ready where rows.isEmpty && model.requestsMissing == 0:
            ContentUnavailableView("No Requests", systemImage: "tray.full").centeredInPage(taken: Self.taken)
        case .ready:
            ForEach(rows, id: \.0) { row, titles in
                VStack(alignment: .leading, spacing: 12) {
                    Text(row.title).font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                        ForEach(titles) { title in
                            SeerrOpenButton(title: title) { RequestTile(title: title) }
                        }
                    }
                }
            }
            // Requests whose pages Seerr didn't give are counted, not hidden; this page has no other way to ask again.
            if let line = RequestsRules.missingLine(model.requestsMissing) {
                HStack(spacing: 12) {
                    Text(line).font(.system(size: 12)).foregroundStyle(.secondary)
                    TryAgainButton { await model.loadRequests() }.controlSize(.small)
                }
            }
        }
    }

    /// The title line and the page's margins: what a message in the middle of the page shares the window with.
    private static let taken: CGFloat = 4 + 52 + 12 + 40
}

/// Discover or Requests with nothing from Seerr: it refused the key or sign-in, or it can't be reached.
struct SeerrUnavailable: View {
    let failure: SeerrError?
    let retry: () async -> Void

    var body: some View {
        let refused = failure.flatMap { $0.refusesSignIn ? $0 : nil }
        ContentUnavailableView {
            Label(refused.map { ConnectionState.seerrFailure($0, signedIn: $0 == .sessionRejected).title } ?? "Can’t Reach Seerr",
                systemImage: refused == nil ? "wifi.exclamationmark" : EmptyStateWords.signedOutSymbol)
        } description: {
            Text(refused?.message ?? "Check its address in Settings › Integrations.")
        } actions: {
            TryAgainButton(retry: retry)
        }
    }
}

/// Requests' poster, the size a poster is on every shelf: a download's accent bar inside its foot, the title, and
/// under it what the row's heading doesn't say, else the year.
struct RequestTile: View {
    static let width: CGFloat = 148
    let title: SeerrTitle

    var body: some View {
        TileBody(caption: title.title, detail: RequestsRules.tileLine(title), width: Self.width) {
            RemoteArt(url: title.posterURL, name: title.posterURL == nil ? title.title : "")
                .aspectRatio(2 / 3, contentMode: .fit)
                .frame(width: Self.width)
                .overlay(alignment: .bottom) {
                    if let bar = RequestsRules.bar(title) { ProgressBar(fraction: bar, fill: .accentColor, spoken: "downloaded").padding(8) }
                }
                .tileArt(cornerRadius: 12, mark: .none)
        }
    }
}
