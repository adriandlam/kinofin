import Foundation
import KinofinModels
import KinofinTestSupport
import Libmpv
import QuartzCore
import Synchronization
import Testing

@testable import KinofinKit
@testable import KinofinMPV

/// mpv through the relay, over real connections. It could send a header itself, but would take it along to any host a
/// redirect names, and it can't be shown one certificate to trust.
@MainActor @Suite struct MPVRelayTests {
    private let header = ServerHeader(name: "CF-Access-Client-Id", value: "9f2c-a-long-secret")

    private func relay(_ files: [String: SecureStubServer.File]) async throws -> (SecureStubServer, ServerRelay, URL) {
        let server = try await SecureStubServer.guarded(needs: header) { request in
            let path = request.path.dropFirst().split(separator: "?").first.map(String.init) ?? ""
            return files[path].map { .file($0) } ?? .status("404 Not Found")
        }
        let client = JellyfinClient(
            baseURL: server.url, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T1",
            transport: URLSessionTransport())
        let relay = try #require(client.makeRelay())
        return (server, relay, try #require(await relay.route()))
    }

    @Test func aFileItsSeeksAndItsSubtitleFile() async throws {
        let (server, relay, route) = try await relay([
            "film.mp4": .init(Fixture.data("subtitles.mp4"), type: "video/mp4"),
            "sidecar.ass": .init(Fixture.data("sidecar.ass")),
        ])
        let (engine, recorder) = try engine(
            MPVMedia(url: route.appending(path: "film.mp4"), sidecars: [9: route.appending(path: "sidecar.ass")]))
        engine.start(at: 30)
        await waitUntil { recorder.events.contains(.landed) }
        #expect(abs((engine.currentTime ?? 0) - 30) < 0.5)
        engine.seek(to: 400)
        await waitUntil { recorder.events.contains(.jumped) }
        #expect(abs((engine.currentTime ?? 0) - 400) < 0.5)
        #expect(await engine.selectInPlace(audio: nil, subtitle: 9, streams: [], changed: ["Subtitle"]))
        engine.close()
        await relay.stop()
        #expect(Set(server.requests.map(\.path)) == ["/film.mp4", "/sidecar.ass"])
        #expect(server.requests.allSatisfy { $0.value(header.name) == header.value })
    }

    @Test func aConvertedStream() async throws {
        let (server, relay, route) = try await relay(ConvertedStream.files())
        let (engine, recorder) = try engine(MPVMedia(url: route.appending(path: "master.m3u8")))
        engine.start(at: 0)
        await waitUntil { recorder.events.contains(.landed) }
        engine.seek(to: 9)
        await waitUntil { recorder.events.contains(.jumped) }
        #expect((engine.currentTime ?? 0) > 7)
        engine.close()
        await relay.stop()
        #expect(server.requests.contains { $0.path.hasPrefix("/hls1/main/") })
        #expect(server.requests.allSatisfy { $0.value(header.name) == header.value })
    }

    /// Its segments come out of the app's memory: the server is asked for their list once, and by the app.
    @Test func aConvertedStreamsSegmentsComeFromTheApp() async throws {
        let (server, relay, route) = try await relay(ConvertedStream.files())
        let client = JellyfinClient(
            baseURL: route, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
            transport: URLSessionTransport())
        var media = MPVMedia(url: route.appending(path: "master.m3u8"))
        media.segments = { stream, _, _ in try? await client.segments(of: stream, lasting: 1) }
        let (engine, recorder) = try engine(media)
        engine.start(at: 0)
        await waitUntil { recorder.events.contains(.landed) }
        engine.seek(to: 9)
        await waitUntil { recorder.events.contains(.jumped) }
        #expect((engine.currentTime ?? 0) > 7 && !recorder.events.contains(.failed))
        // The next stream asks for its own.
        recorder.events = []
        engine.replace(with: media.url.appending(queryItems: [.init(name: "again", value: "1")]), at: 5)
        await waitUntil { recorder.events.contains(.landed) }
        engine.close()
        await relay.stop()
        let lists = server.requests.map(\.path).filter { $0.contains(".m3u8") }
        #expect(lists.map { $0.prefix { $0 != "?" } } == ["/master.m3u8", "/main.m3u8", "/master.m3u8", "/main.m3u8"])
    }

    /// It opens the film with what the app has fetched, the place's segment first: the server isn't asked for the film's
    /// beginning, where it would start to convert, stop, and start again.
    @Test func aConvertedStreamOpensAtItsPlace() async throws {
        let (server, relay, route) = try await relay(ConvertedStream.files())
        let client = JellyfinClient(
            baseURL: route, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
            transport: URLSessionTransport())
        var media = MPVMedia(url: route.appending(path: "master.m3u8"))
        media.segments = { try? await client.segments(of: $0, lasting: 1, from: $1, in: $2) }
        let (engine, recorder) = try engine(media)
        engine.start(at: 7)
        await waitUntil { recorder.events.contains(.landed) }
        // As long as with the server's own list.
        #expect(abs((engine.currentTime ?? 0) - 7) < 0.1 && engine.property("duration").flatMap(Double.init) == 14)
        func asked() -> [String] {
            server.requests.map(\.path).filter { $0.hasPrefix("/hls1/main/") }.map { String($0.dropFirst(11)) }
        }
        #expect(asked().first == "3.mp4" && Set(asked().prefix(3)) == ["3.mp4", "-1.mp4", "4.mp4"])
        #expect(!asked().contains("0.mp4"))
        // At 0:00 it is the film's own beginning, not what mpv opened.
        engine.seek(to: 0)
        await waitUntil { recorder.events.contains(.jumped) }
        #expect((engine.currentTime ?? 9) < 0.1 && asked().contains("0.mp4") && !recorder.events.contains(.failed))
        let folder = engine.handle.folder
        #expect(FileManager.default.fileExists(atPath: folder.path))
        engine.close()
        await waitUntil { engine.handle.gone }
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        await relay.stop()
    }

    /// Resumed, it may open on the keyframe before its place, which is its segment's first.
    @Test func aConvertedStreamResumesOnItsSegment() async throws {
        let (server, relay, route) = try await relay(ConvertedStream.files())
        let client = JellyfinClient(
            baseURL: route, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
            transport: URLSessionTransport())
        var media = MPVMedia(url: route.appending(path: "master.m3u8"))
        media.segments = { try? await client.segments(of: $0, lasting: 1, from: $1, in: $2) }
        media.onKeyframe = true
        let (engine, recorder) = try engine(media)
        engine.start(at: 7.5)
        await waitUntil { recorder.events.contains(.landed) }
        print("resumed at", engine.currentTime ?? -1)
        #expect((5.9...7.55).contains(engine.currentTime ?? 0) && recorder.events.count { $0 == .landed } == 1)
        let asked = server.requests.map(\.path).filter { $0.hasPrefix("/hls1/main/") }.map { String($0.dropFirst(11)) }
        #expect(asked.first == "3.mp4" && !asked.contains("0.mp4"))
        engine.close()
        await relay.stop()
    }

    /// mpv closes a stream, and can still call it off just after, from another thread. What it calls then has to be there.
    @Test func aClosedStreamCanStillBeCalledOff() async throws {
        let handle = Handle(layer: CALayer())
        handle.segments.withLock { $0 = { Data([1]) } }
        var stream = mpv_stream_cb_info()
        #expect(openSegments(Unmanaged.passUnretained(handle).toOpaque(), nil, &stream) == 0)
        #expect(stream.size_fn(stream.cookie) == 1)
        weak var reader: AnyObject? = Unmanaged<AnyObject>.fromOpaque(stream.cookie!).takeUnretainedValue()
        stream.close_fn(stream.cookie)
        // What fetched the list holds it for a moment longer.
        try await Task.sleep(for: .milliseconds(100))
        try #require(reader != nil)
        stream.cancel_fn(stream.cookie)
        #expect(stream.size_fn(stream.cookie) < 0)
        handle.destroy()
        await waitUntil { handle.gone }
    }

    @Test func whatAKilledAppLeftGoes() throws {
        let files = FileManager.default
        let folder = URL.temporaryDirectory.appending(path: "Segments-test-\(UUID())")
        defer { try? files.removeItem(at: folder) }
        for (name, days) in [("left", 2.0), ("playing", 0)] {
            let path = folder.appending(path: name)
            try files.createDirectory(at: path.appending(path: "opening"), withIntermediateDirectories: true)
            try files.setAttributes([.modificationDate: Date.now - days * 86_400], ofItemAtPath: path.path)
        }
        Handle.sweep(folder)
        #expect(try files.contentsOfDirectory(atPath: folder.path) == ["playing"])
    }

    /// Without them mpv goes to the server as it always did, and closed meanwhile it doesn't wait for them.
    @Test func withoutTheAppsSegmentsMPVAsksTheServer() async throws {
        let (server, relay, route) = try await relay(ConvertedStream.files())
        var media = MPVMedia(url: route.appending(path: "master.m3u8"))
        media.segments = { _, _, _ in nil }
        let (first, recorder) = try engine(media)
        first.start(at: 5)
        await waitUntil { recorder.events.contains(.landed) }
        #expect((first.currentTime ?? 0) > 3 && !recorder.events.contains(.failed))
        first.close()
        #expect(server.requests.contains { $0.path == "/master.m3u8" })

        let asked = Mutex(false)
        media.segments = { _, _, _ in
            asked.withLock { $0 = true }
            try? await Task.sleep(for: .seconds(60))
            return nil
        }
        let (second, _) = try engine(media)
        second.start(at: 0)
        await waitUntil { asked.withLock(\.self) }
        second.close()
        let began = ContinuousClock.now
        await waitUntil { second.handle.gone }
        #expect(second.handle.gone && ContinuousClock.now - began < .seconds(5))
        await relay.stop()
    }

    /// A proxy gives up on a server that is still taking the lines out of the film, and mpv asks once. They are waited
    /// for, and load then.
    @Test func linesAProxyGaveUpOnComeLater() async throws {
        let reading = Mutex(true)
        let server = try await SecureStubServer.guarded(needs: header) { request in
            if request.path.contains("Stream.ass") {
                return reading.withLock { $0 }
                    ? .status("504 Gateway Timeout") : .file(.init(Fixture.data("sidecar.ass")))
            }
            if request.path.contains("Stream.vtt") { reading.withLock { $0 = false } }
            return .status("200 OK", body: "{}")
        }
        let client = JellyfinClient(
            baseURL: server.url, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T1",
            transport: URLSessionTransport())
        let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "relay-\(UUID())")))
        let session = PlaybackSession(prefs: prefs, sleep: { try await Task.sleep(for: $0) })
        let film = MediaSource(id: "m1", container: "mkv")
        let (engine, recorder) = try engine()
        engine.start(at: 0)
        await waitUntil { recorder.events.contains(.landed) }
        let added = await engine.addServedSubtitle(
            9, in: [MediaStream(type: .subtitle, index: 9, codec: "ass")],
            of: PlayableCopy(serverID: "s", serverName: "Home", itemID: "i1", source: film), from: client, for: session,
            converted: true)
        #expect(added && server.requests.count { $0.path.contains("Stream.vtt") } == 1)
        #expect(await engine.selectInPlace(audio: nil, subtitle: 9, streams: [], changed: ["Subtitle"]))
        engine.close()
        session.stop()
    }
}
