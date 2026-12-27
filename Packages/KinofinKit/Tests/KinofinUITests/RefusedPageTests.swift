import Foundation
@testable import KinofinKit
import KinofinModels
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinUI

/// Outside its account's hours a server is there and refuses everything. A film's page and a show's, opened then and left
/// open, have what they need to play once it lets the person in, by themselves, as Home and the iPhone's pages do.
@MainActor @Test(arguments: ["m1", "t1"]) func anOpenPageAsksAgainOnceItsServerLetsItIn(id: String) async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let closed = Locked(false)
    let (_, library) = try await signedIn(folder, server: FakeTransport { request in
        closed.value && request.url?.path != "/System/Info/Public" ? (403, Data()) : try homeServer.handle(request)
    })
    closed.value = true
    await library.refreshHome()
    #expect(library.refusing.map(\.serverID) == ["s1"])
    let page = library.detail(MergedItem(serverID: "s1", item: try #require((movies + shows).first { $0.id == id })))
    let view = page.isShow ? AnyView(ShowView(model: page)) : AnyView(MovieView(model: page))
    let window = farWindow(view.environment(library), size: CGSize(width: 1000, height: 1000))
    defer { window.orderOut(nil) }
    await waitUntil { page.loaded }
    #expect(page.loaded && !page.offersPlay)

    closed.value = false
    await library.refreshHome()
    #expect(library.refusing.isEmpty)
    await waitUntil { page.offersPlay }
    #expect(page.offersPlay && page.model.answeringServers == ["s1"])
}
