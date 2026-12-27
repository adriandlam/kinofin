#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

struct WatchlistRequestSheet: View {
    let titles: [TraktTitle]
    let statuses: [String: SeerrStatus]
    var options: [SeerrMediaType: SeerrRequestOptions] = [:]
    var getDestination: (SeerrMediaType) -> WatchlistRequests.Destination? = { _ in .automatic }
    var setDestination: (SeerrMediaType, WatchlistRequests.Destination) -> Void = { _, _ in }
    var send: (([TraktTitle]) async -> [TraktTitle.ID: SeerrError])? = nil
    var didSend: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @State var chosen: Set<TraktTitle.ID> = []
    @State private var sending = false
    @State private var failed = 0
    @State var problem: String? = nil
    @ScaledMetric(relativeTo: .body) private var posterWidth = 32.0

    var body: some View {
        let statuses = statuses
        let open = Set(titles.filter { note(for: $0, statuses: statuses) == nil }.map(\.id))
        let picked = chosen.intersection(open)
        let selected = titles.filter { picked.contains($0.id) }
        let allPicked = !open.isEmpty && picked == open
        NavigationStack {
            List {
                Section {
                    SelectionRow(mark: allPicked ? .on : picked.isEmpty ? .off : .some) {
                        chosen = allPicked ? [] : open
                    } content: {
                        Text("All Titles")
                    }
                    .disabled(open.isEmpty)
                    .accessibilityValue(allPicked ? "All chosen" : picked.isEmpty ? "None chosen" : "Some chosen")
                } footer: {
                    if let problem { Text(problem) }
                }

                Section {
                    ForEach(titles) { title in
                        titleRow(
                            title, note: note(for: title, statuses: statuses),
                            selected: picked.contains(title.id))
                    }
                } footer: {
                    if titles.contains(where: { $0.kind == .show }) {
                        Text("TV requests include every season that’s still missing and hasn’t been requested.")
                    }
                }

                if !selected.isEmpty {
                    Section {
                        if selected.contains(where: { $0.kind == .movie }) { destination(.movie) }
                        if selected.contains(where: { $0.kind == .show }) { destination(.tv) }
                    }
                }
            }
            .disabled(sending)
            .fitsSheet()
            .navigationTitle("Request Titles")
            .navigationBarTitleDisplayMode(.inline)
            // "Request 2 Titles" beside it says the same, and leaves it no room.
            .toolbar(removing: .title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(sending) }
                ToolbarItem(placement: .confirmationAction) {
                    if sending {
                        LoadingIndicator(small: true).accessibilityLabel("Requesting Titles")
                    } else {
                        Button(actionTitle(selected.count), role: .confirm) { confirm(selected) }
                            .tint(.white).foregroundStyle(.black).disabled(selected.isEmpty)
                    }
                }
            }
            .touchHaptic(.error, trigger: failed)
        }
        .fittedSheet()
        .interactiveDismissDisabled(sending)
        .preferredColorScheme(.dark)
    }

    private func note(for title: TraktTitle, statuses: [String: SeerrStatus]) -> String? {
        guard let seerrTitle = title.seerrTitle, seerrTitle.tmdbID > 0 else { return "Unavailable to Request" }
        return WatchlistRequests.statusLabel(statuses[seerrTitle.id])
    }

    private func titleRow(_ title: TraktTitle, note: String?, selected: Bool) -> some View {
        let year = title.year.map(String.init)
        let width = min(posterWidth, 48)
        return SelectionRow(mark: note != nil ? .taken : selected ? .on : .off) {
            chosen.formSymmetricDifference([title.id])
        } content: {
            HStack(spacing: 12) {
                poster(title).frame(width: width, height: width * 1.5).clipShape(.rect(cornerRadius: 4))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title.title).font(.body)
                    if let year { Text(year).font(.subheadline).foregroundStyle(.secondary) }
                    if let note { Text(note).font(.subheadline).foregroundStyle(.secondary) }
                }
            }
        }
        .accessibilityLabel([title.title, year, note].compactMap { $0 }.joined(separator: ", "))
    }

    private func poster(_ title: TraktTitle) -> some View {
        let request = title.posterURL.map { URLRequest(url: $0) }
        return HomePicture(request: request, artwork: .backdrop)
    }

    private func destination(_ type: SeerrMediaType) -> some View {
        WatchlistDestinationPicker(
            type: type, options: options[type],
            selection: Binding(
                get: { getDestination(type) },
                set: { value in
                    if let value { setDestination(type, value) }
                }
            ))
    }

    private func actionTitle(_ count: Int) -> String {
        count == 0 ? "Request" : count == 1 ? "Request 1 Title" : "Request \(count) Titles"
    }

    private func confirm(_ selected: [TraktTitle]) {
        guard let send else { return }
        sending = true
        problem = nil
        Task {
            let failures = await send(selected)
            sending = false
            if failures.isEmpty {
                didSend()
                dismiss()
            } else {
                chosen = Set(failures.keys)
                let errors = selected.compactMap { failures[$0.id] }
                let message = Self.failureLine(count: failures.count, errors: errors)
                problem = message
                failed += 1
                AccessibilityNotification.Announcement(message).post()
            }
        }
    }

    static func failureLine(count: Int, errors: [SeerrError]) -> String {
        var seen: Set<String> = []
        let reason = errors.map(\.message).filter { seen.insert($0).inserted }.joined(separator: " ")
        let countLine = count == 1 ? "1 title couldn’t be requested." : "\(count) titles couldn’t be requested."
        return "\(countLine) \(reason)"
    }
}

struct RemoteWatchlistRequestSheet: View {
    let titles: [TraktTitle]
    let didSend: () -> Void
    @Environment(SeerrModel.self) private var seerr: SeerrModel?
    @Environment(WatchlistRequests.self) private var requests: WatchlistRequests?

    var body: some View {
        WatchlistRequestSheet(titles: titles, statuses: seerr?.watchlistStatuses ?? [:], options: seerr?.requestOptions ?? [:],
            getDestination: { requests?.destination(for: $0, manual: true) ?? .automatic },
            setDestination: { type, value in requests?.setDestination(value, for: type, rerun: false) },
            send: requests.map { requests in { await requests.requestManually($0) } }, didSend: didSend)
            .task { await seerr?.loadRequestOptions(refresh: true) }
    }
}

struct WatchlistDestinationPicker: View {
    let type: SeerrMediaType
    let options: SeerrRequestOptions?
    @Binding var selection: WatchlistRequests.Destination?

    var body: some View {
        let title = type == .movie ? "Movies" : "TV Shows"
        let rows = options.map { WatchlistRequests.rows(for: type, options: $0) } ?? []
        if rows.count > 1 || selection == nil {
            Picker(title, selection: $selection) {
                if selection == nil {
                    Text("Choose a Destination").tag(nil as WatchlistRequests.Destination?).disabled(true)
                }
                ForEach(rows) { row in Text(row.title).tag(Optional(row.id)) }
            }
            .pickerStyle(.navigationLink)
        } else {
            LabeledContent(title, value: "Automatic")
        }
    }
}
#endif
