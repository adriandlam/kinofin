#if os(iOS)
#if DEBUG
import Foundation
import KinofinKit
import KinofinModels
import SwiftUI
import UIKit

/// The Live TV page with invented channels, at 8:18 PM. `library-live-tv`: Library with the row that leads there.
/// `live-tv-servers`: two servers, with one name on both. `live-tv-long`: five hundred channels.
struct LiveTVGalleryPage: View {
    static let names = [
        "library-live-tv", "live-tv", "live-tv-servers", "live-tv-long", "live-tv-no-guide", "live-tv-away",
        "live-tv-empty", "live-tv-loading",
    ]
    let screen: String
    @State private var favorites: Set<String>
    @State private var home = HomeModel(
        cache: HomeCache(
            file: FileManager.default.temporaryDirectory.appending(path: "live-tv-gallery-\(UUID())/home.json")),
        fetch: { servers in
            servers.map { .init(serverID: $0.id, outcome: $0.id == "house" ? .unreachable : .home(.init())) }
        })

    init(screen: String) {
        self.screen = screen
        _favorites = State(
            initialValue: screen == "live-tv-long" || screen == "live-tv-no-guide"
                ? [] : ["films/channel-0", "films/channel-3", "house/channel-0"])
    }

    var body: some View {
        if screen == "live-tv-away" {
            page.environment(home).task {
                await home.replaceServers(servers)
                await home.refresh()
            }
        } else {
            page
        }
    }

    private var servers: [SignedInServer] {
        Array(LiveTVSamples.servers.prefix(screen == "live-tv-servers" || screen == "live-tv-away" ? 2 : 1))
    }

    private var page: some View {
        let count = screen == "live-tv-long" ? 500 : screen == "live-tv-empty" ? 0 : 12
        let channels =
            screen == "live-tv-loading"
            ? [:] : ["films": LiveTVSamples.channels(count), "house": LiveTVSamples.channels(5)]
        return LiveTVScreen(
            servers: servers, channels: channels, loaded: screen != "live-tv-loading", failed: false,
            down: screen == "live-tv-away" ? ["house"] : [],
            targets: [TitlePageSamples.target],
            programs: { screen == "live-tv-no-guide" ? [] : LiveTVSamples.programs($0.channel) },
            keepsRoom: { _ in screen != "live-tv-no-guide" },
            isFavorite: { favorites.contains("\($0.serverID)/\($0.channel.id)") },
            setFavorite: { row, on in
                let id = "\(row.serverID)/\(row.channel.id)"
                if on { favorites.insert(id) } else { favorites.remove(id) }
            },
            play: { _, _ in }, retry: {}, now: { LiveTVSamples.now }
        )
        .environment(\.images, LiveTVSamples.logos)
    }
}

@MainActor private enum LiveTVSamples {
    static let now = Calendar.current.date(from: DateComponents(year: 2026, month: 6, day: 12, hour: 20, minute: 18))!
    static let servers = [("films", "Open Films"), ("house", "Harbour House")].map { id, name in
        SignedInServer(
            id: id, name: name,
            client: JellyfinClient(
                baseURL: URL(string: "https://\(id).example.com")!,
                identity: ClientIdentity(deviceID: "gallery", deviceName: "Gallery"), token: "t", userID: "alex",
                transport: NoAnswer()))
    }
    private struct NoAnswer: HTTPTransport {
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            throw URLError(.notConnectedToInternet)
        }
    }
    /// A number, a name, what is on and what is next, each with its minutes from now.
    private static let list: [(number: String, name: String, on: (String, Int, Int)?, next: (String, Int)?)] = [
        ("1", "Harbour News", ("News at Eight", -18, 12), ("Weather", 12)),
        ("2", "Northern Sport", ("Match of the Evening", -48, 57), ("Sport Tonight", 57)),
        ("2.1", "Northern Sport Extra", ("Indoor Rowing", -3, 27), nil),
        ("3", "Classic Films", ("Cosmos Laundromat", -98, 4), ("Sprite Fright", 4)),
        (
            "4", "Open Cinema of the Harbour and the Northern Coast",
            ("The Long Interview With Everybody Who Was at the Opening of the New Bridge", -33, 42),
            ("Harbour Stories: The Winter the Ferries Stopped Running", 42)
        ),
        ("5", "Harbour Weather", ("Weather", -3, 2), ("Harbour Traffic", 2)),
        ("6", "Quiet Coast", nil, ("Morning on the Coast", 102)),
        ("6.1", "Quiet Coast Two", nil, nil),
        ("7", "Short Stop", ("Caminandes", -8, 2), ("Paper Boats", 2)),
        ("8", "Island One", ("Night Pictures", -18, 42), ("Island Kitchen", 42)),
        ("15.1", "Island Kids", ("Big Buck Bunny", -10, 0), ("Glass Half", 1)),
        ("16.2", "Island Nature", ("Tides", -78, 102), ("The Lighthouse Keeper’s Garden", 102)),
    ]

    static func channels(_ count: Int) -> [LiveChannel] {
        (0..<count).map { place in
            let entry = list[place % list.count]
            let number = place < list.count ? entry.number : String(place + 10)
            var item = BaseItem(id: "channel-\(place)", name: entry.name, serverID: "", type: .channel)
            if place % 5 != 4 { item.imageTags = ["Primary": "logo"] }
            return LiveChannel(item: item, number: number)
        }
    }

    static func programs(_ channel: LiveChannel) -> [LiveProgram] {
        guard let place = channel.id.split(separator: "-").last.flatMap({ Int($0) }) else { return [] }
        let entry = list[place % list.count]
        func program(_ name: String, _ start: Int, _ end: Int) -> LiveProgram {
            LiveProgram(
                channelID: channel.id, name: name, start: now.addingTimeInterval(Double(start) * 60),
                end: now.addingTimeInterval(Double(end) * 60))
        }
        return [entry.on.map(program), entry.next.map { program($0.0, $0.1, $0.1 + 30) }].compactMap(\.self)
    }

    /// Logos as servers have them: some white, some black, some wide and some square, on nothing.
    static let logos = TouchImageSource(
        picture: { _, _ in nil },
        data: { request in
            let place =
                request.url?.pathComponents.lazy.compactMap { $0.split(separator: "-").last.flatMap { Int($0) } }.first
                ?? 0
            let size = place % 3 == 0 ? CGSize(width: 120, height: 120) : CGSize(width: 320, height: 90)
            let format = UIGraphicsImageRendererFormat()
            (format.scale, format.opaque) = (1, false)
            return UIGraphicsImageRenderer(size: size, format: format).pngData { _ in
                let words = place % 3 == 0 ? "\(place + 1)" : "coast \(place + 1)"
                let font = UIFont.systemFont(ofSize: 76, weight: .heavy)
                let color = place % 2 == 0 ? UIColor.white : .black
                let text = NSAttributedString(string: words, attributes: [.font: font, .foregroundColor: color])
                let box = text.size()
                text.draw(at: CGPoint(x: (size.width - box.width) / 2, y: (size.height - box.height) / 2))
            }
        }, prefetch: { _ in })
}
#endif
#endif
