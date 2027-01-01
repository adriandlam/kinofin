#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

struct RequestControl<Caption: View>: View {
    let selection: RequestMenuSelection
    let choose: @MainActor (RequestQuality, RequestTarget?) -> Void
    @ViewBuilder let caption: () -> Caption

    var body: some View {
        Group {
            if selection.title.mediaType == .tv {
                Button { choose(selection.defaultQuality, nil) } label: { caption() }
            } else if let quality = selection.direct {
                Button { choose(quality, nil) } label: { caption() }
            } else if selection.settled {
                Menu { selection.contents(choose: choose) } label: { caption() }
                    .menuOrder(.fixed)
            } else {
                // The spinner in the caption's place, keeping the button's size; dark, as the white button's own tint
                // would draw it white on white.
                Button {} label: { caption().hidden().overlay { LoadingIndicator(small: true).tint(.black) } }
                    .allowsHitTesting(false)
            }
        }
        .disabled(!selection.hasChoices)
    }
}

@MainActor struct RequestMenuSelection {
    let title: SeerrTitle
    var options: SeerrRequestOptions? = nil
    var settled = true
    var lastQuality: RequestQuality? = nil
    /// Asks Seerr for the profiles again when they didn't load: the menu's Try Again.
    var retry: (@MainActor () async -> Void)? = nil

    private var choices: [RequestChoice] { RequestRules.choices(title, options: options, profiles: [:]) }
    var defaultQuality: RequestQuality { RequestRules.defaultQuality(choices.filter(\.open), last: lastQuality) }
    var direct: RequestQuality? { options.flatMap { RequestRules.oneClick(title, options: $0) } }

    var hasChoices: Bool { title.mediaType == .tv || choices.contains(where: \.open) }

    var missingProfiles: Bool { RequestRules.missingProfiles(choices, options: options) }

    @ViewBuilder func item(choose: @escaping @MainActor (RequestQuality, RequestTarget?) -> Void) -> some View {
        if title.mediaType == .tv {
            Button("Request…", systemImage: "plus") { choose(defaultQuality, nil) }
        } else if let direct {
            // Beside one asked for already it says which: 4K after 1080p.
            Button(RequestRules.open(title.status) ? "Request" : "Request in \(direct.title)", systemImage: "plus") {
                choose(direct, nil)
            }
        } else if settled && hasChoices {
            Menu("Request", systemImage: "plus") { contents(choose: choose) }.menuOrder(.fixed)
        }
    }

    @ViewBuilder func contents(choose: @escaping @MainActor (RequestQuality, RequestTarget?) -> Void) -> some View {
        if options != nil {
            // A row per quality, its server under it; or, with profiles to pick, each server a header ("Bristol") over
            // its own. One of Seerr's other servers goes along by its id.
            ForEach(lines) { line in
                switch line {
                case .profiles(let quality, let server, let header, let profiles, let open):
                    Section(header) {
                        ForEach(profiles) { profile in
                            Button { choose(quality, RequestTarget(server: server, profile: profile.id)) } label: {
                                Text(profile.name)
                                if let note = profile.note { Text(note) }
                            }
                            .disabled(!open)
                        }
                    }
                case .quality(let quality, let server, let detail, let open):
                    Button { choose(quality, server.map { RequestTarget(server: $0) }) } label: {
                        Text(quality.title)
                        if let detail { Text(detail) }
                    }
                    .disabled(!open)
                }
            }
            if missingProfiles { Button("Couldn’t Load Profiles") {}.disabled(true) }
        } else {
            Button(defaultQuality.title) { choose(defaultQuality, nil) }
            Button("Couldn’t Load Profiles") {}.disabled(true)
            if let retry { Button("Try Again", systemImage: "arrow.clockwise") { Task { await retry() } } }
        }
    }

    var lines: [RequestMenuLine] { RequestRules.menuLines(title, options: options) }
}
#endif
