import KinofinKit
import KinofinModels
import SwiftUI

/// Request's choices, in a popover off the button that opened it: the profiles the person may ask for, under the
/// server they go to ("Bristol"), Seerr's own marked Default (owner, 2026-12-08: "the popup that shows up should be
/// profiles that the user has"). With no profiles to choose, each quality is one row, its server beside it. The pointer
/// or the arrows move the highlight, Return asks for the highlighted row, Escape closes; it opens on the profile asked
/// for last. Drawn on the popover's own glass, with a menu's flat highlight and nothing animated, so it is there in the
/// click.
struct RequestChoices: View {
    let model: RequestPageModel
    let pick: (RequestPick) -> Void
    @State private var highlighted: RequestPick.ID?
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let picks = model.options == nil ? model.picks.filter { $0.quality == model.defaultQuality } : model.picks
        VStack(alignment: .leading, spacing: 1) {
                ForEach(Array(picks.enumerated()), id: \.element.id) { index, item in
                    // A header only over a destination that lists its profiles; quality rows name themselves.
                    if let group = item.group, index == 0 || picks[index - 1].quality != item.quality || picks[index - 1].serverID != item.serverID {
                        Text(group)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.top, index == 0 ? 4 : 10)
                            .padding(.bottom, 2)
                            .accessibilityAddTraits(.isHeader)
                    }
                    row(item)
                }
                if model.options == nil || model.missingProfiles {
                    Text("Couldn’t Load Profiles").foregroundStyle(.secondary).padding(.horizontal, 10)
                    TryAgainButton { await model.retryOptions() }
                        .padding(.horizontal, 10)
                }
        }
        .padding(6)
        .frame(width: 260)
        .focusable(interactions: .edit)
        .focusEffectDisabled()
        .focused($focused)
        .onAppear {
            highlighted = model.firstPick?.id
            focused = true
        }
        .onKeyPress(.upArrow) { move(-1, in: picks) }
        .onKeyPress(.downArrow) { move(1, in: picks) }
        .onKeyPress(.return) {
            guard let item = picks.first(where: { $0.id == highlighted && $0.open }) else { return .ignored }
            choose(item)
            return .handled
        }
        .onKeyPress(.escape) {
            dismiss()
            return .handled
        }
    }

    private func row(_ item: RequestPick) -> some View {
        let lit = item.open && highlighted == item.id
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(item.title).font(.system(size: 13)).lineLimit(1)
            Spacer(minLength: 0)
            if let detail = item.detail {
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 28)
        .foregroundStyle(item.open ? .primary : .tertiary)
        .background(Color.primary.opacity(lit ? 0.08 : 0), in: .rect(cornerRadius: 6))
        .contentShape(.rect)
        .onHover { inside in
            if inside, item.open { highlighted = item.id }
        }
        .onTapGesture {
            if item.open { choose(item) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.profileID == nil ? item.title : "\(item.title), \(item.group ?? item.quality.title)")
        .accessibilityValue(item.detail ?? "")
        .accessibilityAddTraits(item.open ? .isButton : [])
        .accessibilityAction { if item.open { choose(item) } }
    }

    private func move(_ step: Int, in picks: [RequestPick]) -> KeyPress.Result {
        let open = picks.filter(\.open).map(\.id)
        guard !open.isEmpty else { return .ignored }
        let at = highlighted.flatMap(open.firstIndex(of:)) ?? (step > 0 ? -1 : open.count)
        highlighted = open[min(max(at + step, 0), open.count - 1)]
        return .handled
    }

    private func choose(_ item: RequestPick) {
        dismiss()
        pick(item)
    }
}


/// One row of Request's popover: a profile under its quality, or the quality itself when there's no profile to
/// choose (owner, 2026-12-08: "the popup that shows up should be profiles that the user has").
struct RequestPick: Hashable, Identifiable {
    let quality: RequestQuality
    /// One of Seerr's other servers, sent with the request; nil is the quality's default server.
    var serverID: Int?
    var profileID: Int?
    let title: String
    /// "Default", the server's or the profile's name under a quality row, or why the quality can't be asked for again.
    var detail: String?
    var open = true
    /// The header a profile sits under: its server, "Bristol".
    var group: String?
    var id: String { "\(quality)-\(serverID ?? -1)-\(profileID ?? -1)" }
    /// What the pick adds to its quality when asked for: the server and profile, nil where it names neither.
    var target: RequestTarget? { serverID == nil && profileID == nil ? nil : RequestTarget(server: serverID, profile: profileID) }
}

@MainActor extension RequestPageModel {
    var picks: [RequestPick] {
        let lines = menuLines
        let groupsProfiles = lines.contains {
            if case .profiles(_, _, _, _, open: true) = $0 { return true }
            return false
        }
        return lines.flatMap { line -> [RequestPick] in
            switch line {
            case .quality(let quality, let server, let detail, let open):
                if quality == .both, groupsProfiles { return [] }
                return [RequestPick(quality: quality, serverID: server, title: quality.title, detail: detail, open: open)]
            case .profiles(let quality, let server, let header, let profiles, true):
                return profiles.map {
                    RequestPick(quality: quality, serverID: server, profileID: $0.id, title: $0.name, detail: $0.note, group: header)
                }
            case .profiles(let quality, _, _, _, false):
                return [RequestPick(quality: quality, title: quality.title, detail: choices.first { $0.quality == quality }?.taken, open: false)]
            }
        }
    }

    /// The popover opens on this title's remembered profile, or Seerr's default: never on one of Seerr's other servers.
    var firstPick: RequestPick? {
        let quality = defaultQuality
        let current = profiles[quality == .uhd] ?? RequestRules.server(quality, options: options)?.profileID
        let open = picks.filter { $0.open && $0.serverID == nil }
        return open.first { $0.quality == quality && ($0.profileID == nil || $0.profileID == current) } ?? open.first
    }
}

struct RequestSeasonsSelection: Identifiable {
    let page: RequestPageModel
    let quality: RequestQuality
    /// The server and profile picked in Request's popover, for `quality`; nil is Seerr's default.
    let target: RequestTarget?
    var id: ObjectIdentifier { ObjectIdentifier(page) }
}

@MainActor extension LibraryModel {
    func requestMoreSeasons(_ show: SeerrTitle) async {
        let page = seerr.page(show)
        // Seasons may have arrived since the poster was fetched. Ask again before offering any of them.
        await page.load()
        guard case .partialShow(_, let current)? = path.last, current.id == show.id else { return }
        if let failure = page.loadFailure {
            cards.show(CornerCard(symbol: "exclamationmark.triangle.fill", symbolColor: Palette.red,
                title: "Couldn’t Load Seasons", detail: failure.message))
        } else if page.canRequest {
            await askForRequest(page)
        } else {
            cards.show(CornerCard(title: "No Seasons to Request", detail: show.title))
        }
    }

    func beginRequest(_ page: RequestPageModel) async -> Bool {
        await seerr.loadRequestOptions()
        guard page.canRequest else { return false }
        if page.asksSeasons {
            await askForRequest(page)
            return false
        }
        if let direct = page.directQuality {
            await sendRequest(page, quality: direct)
            return false
        }
        return page.choices.contains(where: \.open)
    }

    func askForRequest(_ page: RequestPageModel, pick: RequestPick? = nil) async {
        if page.asksSeasons {
            if !page.loaded { await page.load() }
            guard page.canRequest else { return }
            requestSeasons = RequestSeasonsSelection(page: page, quality: pick?.quality ?? page.defaultQuality, target: pick?.target)
        } else if let pick {
            await sendRequest(page, quality: pick.quality, to: pick.target)
        }
    }

    func sendRequest(_ page: RequestPageModel, quality: RequestQuality, to target: RequestTarget? = nil, seasons: [Int]? = nil) async {
        if await page.request(quality, to: target, seasons: seasons) {
            cards.show(CornerCard(title: "Requested", detail: page.title.title))
        } else {
            showRefusal(page)
        }
    }

    func cancelRequest(_ page: RequestPageModel) async {
        if await page.cancel() {
            cards.show(CornerCard(title: "Request Cancelled", detail: page.title.title))
        } else {
            showRefusal(page)
        }
    }

    private func showRefusal(_ page: RequestPageModel) {
        guard let refusal = page.refusal else { return }
        cards.show(CornerCard(symbol: "exclamationmark.triangle.fill", symbolColor: Palette.red, title: refusal.title, detail: refusal.message))
        page.refusal = nil
    }
}
