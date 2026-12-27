import AppKit
import Foundation
@testable import KinofinKit
import KinofinModels
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinUI

private let adaJSON = Data(
    """
    {"Name":"Ada Example","Id":"p1","ServerId":"s1","Type":"Person","PremiereDate":"1956-07-09T00:00:00.0000000Z",
     "EndDate":"2020-03-01T00:00:00.0000000Z","ProductionLocations":["Concord, California, USA"],
     "Overview":"Ada Example began on the stage in Concord.\\n\\nShe made forty films, most of them by the sea.",
     "ImageTags":{"Primary":"ap"}}
    """.utf8)

/// A person's page says who they are from their Jellyfin item: born when and where, died when, and the biography.
@Test func aPersonsFacts() throws {
    let ada = try JellyfinJSON.decoder.decode(BaseItem.self, from: adaJSON)
    #expect(ada.productionLocations == ["Concord, California, USA"] && ada.premiereDate != nil && ada.endDate != nil)
    #expect(ada.lifeFacts == ["Born July 9, 1956, in Concord, California, USA", "Died March 1, 2020"])
    // What isn't known isn't said.
    var known = ada
    known.endDate = nil
    known.productionLocations = []
    #expect(known.lifeFacts == ["Born July 9, 1956"])
    known.premiereDate = nil
    known.productionLocations = ["Lisbon"]
    #expect(known.lifeFacts == ["Born in Lisbon"])
    #expect(BaseItem(id: "p2", name: "Ben Sample", serverID: "s1", type: "Person").lifeFacts.isEmpty)
}

/// A cast face's page opens with the person: their picture, name, facts and the whole biography above their titles.
@MainActor @Test func personPageRenders() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = FakeTransport { request in
        request.url?.path == "/Items/p1" ? (200, adaJSON) : try homeServer.handle(request)
    }
    let (app, library) = try await signedIn(folder, server: server)
    let ada = PageRules.people([Person(id: "p1", name: "Ada Example", type: "Actor", primaryImageTag: "ap")], serverID: "s1")[0]
    library.open(ada)
    let rep = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900), name: "person",
        appearance: .darkAqua, until: { _ in server.requests.contains { $0.url?.path == "/Items/p1" } })
    #expect(hasContent(rep))
    #expect(server.requests.contains { $0.url?.path == "/Items/p1" })
}
