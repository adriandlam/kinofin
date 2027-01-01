import Foundation
import KinofinTestSupport
import Synchronization
import Testing
@testable import KinofinKit

private final class SampleTransport: BitrateTestTransport {
    private let size: Int
    private let stalls: Bool
    private let slowHalf: Duration?
    private let recorded = Mutex<[URLRequest]>([])
    private let cancelled = Mutex(false)

    init(size: Int = JellyfinClient.bitrateTestSize, stalls: Bool = false, slowHalf: Duration? = nil) {
        self.size = size
        self.stalls = stalls
        self.slowHalf = slowHalf
    }

    var requests: [URLRequest] { recorded.withLock { $0 } }
    var didCancel: Bool { cancelled.withLock { $0 } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw JellyfinError.unreachable }

    func bitrateTestChunks(_ request: URLRequest) -> AsyncThrowingStream<Int, any Error> {
        recorded.withLock { $0.append(request) }
        return AsyncThrowingStream { continuation in
            continuation.onTermination = { [weak self] reason in
                if case .cancelled = reason { self?.cancelled.withLock { $0 = true } }
            }
            if let slowHalf {
                Task {
                    for wait in [slowHalf, .milliseconds(10)] {
                        try? await Task.sleep(for: wait)
                        continuation.yield(size / 2)
                    }
                    continuation.finish()
                }
                return
            }
            continuation.yield(size)
            if !stalls { continuation.finish() }
        }
    }
}

private func client(
    _ transport: SampleTransport, host: String = "example.test", isThere: @escaping @Sendable () async -> Bool = { true }
) -> JellyfinClient {
    JellyfinClient(baseURL: URL(string: "https://\(host)/jellyfin")!, identity: ClientIdentity(deviceID: "test", deviceName: "Test"),
        token: "fixture", transport: transport, isThere: isThere)
}

/// The test carries the sign-in, which goes nowhere before the server has said who it is.
@Test func aServerYetToSayWhoItIsIsNotMeasured() async {
    let transport = SampleTransport()
    #expect(await client(transport, isThere: { false }).measureBitrate() == nil && transport.requests.isEmpty)
}

@Test func anInterruptedBitrateTestCountsOnlyBytesReceivedAtTheDeadline() async throws {
    let transport = SampleTransport(size: 150_000, stalls: true)
    let rate = await client(transport).measureBitrate(timeout: .milliseconds(100))
    #expect(rate == 12_000_000)
    #expect(transport.didCancel)
    let request = try #require(transport.requests.first)
    #expect(request.httpMethod == "GET")
    #expect(request.url?.path == "/jellyfin/Playback/BitrateTest")
    #expect(request.url?.query == "size=1572864")
    #expect(request.value(forHTTPHeaderField: "Authorization")?.contains("fixture") == true)
}

/// A server far away sends its first half slowly however fast the line is. Timed with it, this one reads 40 Mbps.
@Test func theBitrateTestIsTimedOnceTheConnectionIsUpToSpeed() async throws {
    let rate = try #require(await client(SampleTransport(slowHalf: .milliseconds(300))).measureBitrate())
    #expect(rate > 45_000_000)
}

/// More than half has come and then nothing: the whole of it is timed, or a slow line would count as not measured.
@Test func aBitrateTestThatStallsAfterHalfwayStillReads() async {
    let transport = SampleTransport(size: 900_000, stalls: true)
    #expect(await client(transport).measureBitrate(timeout: .milliseconds(100)) == 72_000_000)
}

@MainActor @Test func serverSpeedDeduplicatesAndExpiresByServerAndNetwork() async {
    let time = Mutex(ContinuousClock.now)
    let speed = ServerSpeed(now: { time.withLock { $0 } })
    let transport = SampleTransport()
    let servers = ["home": client(transport), "away": client(transport, host: "away.example.test")]
    speed.start(servers)
    #expect(speed.rates(for: servers).isEmpty)
    #expect(transport.requests.isEmpty)

    speed.path = "wifi,router-a"
    speed.start(servers)
    speed.start(servers)
    #expect(!(await speed.rates(for: servers, waitingUntil: .now + .seconds(30))).isEmpty)
    #expect(!(await speed.rates(for: servers.filter { $0.key == "away" }, waitingUntil: .now + .seconds(30))).isEmpty)
    #expect(transport.requests.count == 2)

    for path in ["cellular", "wifi,router-b"] {
        speed.path = path
        #expect(speed.rates(for: servers).isEmpty)
    }
    speed.path = "wifi,router-a"
    time.withLock { $0 += .seconds(599) }
    #expect(speed.rates(for: servers).keys.count == 2)
    time.withLock { $0 += .seconds(1) }
    #expect(speed.rates(for: servers).isEmpty)
    speed.start(servers.filter { $0.key == "home" })
    #expect(!(await speed.rates(for: servers, waitingUntil: .now + .seconds(30))).isEmpty)
    #expect(transport.requests.count == 3)
}

/// What the last test read is kept for each server and network, over launches, and half of it counts. Not on a mobile
/// network, which is another one in every street, nor once a film had to step down.
@MainActor @Test func theLastReadingStands() async throws {
    let prefs = Preferences(defaults: testDefaults(suiteName: "last-reading-\(UUID())")!)
    let film = LinkSpeed.floor + 1
    let (home, away) = (client(SampleTransport()), client(SampleTransport(), host: "away.example.test"))
    func launch(_ path: String) -> ServerSpeed {
        let speed = ServerSpeed(prefs: prefs)
        speed.path = path
        return speed
    }
    var read = 0
    for path in ["wifi,router-a", "cellular"] {
        let speed = launch(path)
        #expect(!speed.carries(film, from: "home", home))
        #expect(speed.carries(film - 1, from: "home", home), "no test would make it lighter")
        speed.start(["home": home])
        read = try #require(await speed.rates(for: ["home": home], waitingUntil: .now + .seconds(30))["home"])
        #expect(speed.carries(film, from: "home", home) == (path != "cellular"))
    }
    let speed = launch("wifi,router-a")
    #expect(speed.carries(film, from: "home", home) && !speed.carries(nil, from: "home", home))
    #expect(!speed.carries(read * 100, from: "home", home))
    #expect(!speed.carries(film, from: "home", away) && !speed.carries(film, from: "away", home))
    #expect(!launch("wifi,router-b").carries(film, from: "home", home))
    speed.start(["home": home])
    #expect(await !speed.rates(for: ["home": home], waitingUntil: .now + .seconds(30)).isEmpty)
    #expect(!prefs.testedRates.isEmpty && !"\(prefs.testedRates)".contains("example"), "no address is written down")
    speed.forget("home", home)
    #expect(!speed.carries(film, from: "home", home) && speed.rates(for: ["home": home]).isEmpty)
    // A test under way as the film steps down is called off: it put back what had just been forgotten.
    speed.start(["home": home])
    speed.forget("home", home)
    #expect(!speed.callOff("home", home))
}

/// Read in a slow minute, the speed stood for ten, and films came lighter over a line that was fast again. What a
/// stream carried takes its place once that is more, for as long as the reading had left. Less says nothing: a light
/// film asks for little.
@MainActor @Test func aStreamThatCarriedMoreTakesTheReadingsPlace() async throws {
    let time = Mutex(ContinuousClock.now)
    let speed = ServerSpeed(now: { time.withLock { $0 } })
    let home = client(SampleTransport())
    speed.path = "wifi"
    speed.carried(8_000_000, from: "home", home)
    #expect(speed.rates(for: ["home": home]).isEmpty, "nothing was read yet")
    speed.start(["home": home])
    let read = try #require(await speed.rates(for: ["home": home], waitingUntil: .now + .seconds(30))["home"])
    speed.carried(read - 1, from: "home", home)
    #expect(speed.rates(for: ["home": home])["home"] == read)
    time.withLock { $0 += .seconds(599) }
    speed.carried(read + 1, from: "home", home)
    #expect(speed.rates(for: ["home": home])["home"] == read + 1)
    speed.path = "cellular"
    speed.carried(read + 2, from: "home", home)
    #expect(speed.rates(for: ["home": home]).isEmpty, "another network's is its own")
    speed.path = "wifi"
    time.withLock { $0 += .seconds(1) }
    #expect(speed.rates(for: ["home": home]).isEmpty, "and it is read again when it would have been")
}

/// Both were read in the same slow spell. One server's stream carrying twice what its test read says so of the other's
/// too: that one goes, and the next film from there is tested anew. A little more says nothing of the others.
@MainActor @Test func aLineFastAgainForgetsWhatTheOtherServersRead() async throws {
    let speed = ServerSpeed()
    let transport = SampleTransport()
    let home = client(transport)
    let servers = ["home": home, "away": client(transport, host: "away.example.test")]
    for path in ["cellular", "wifi"] {
        speed.path = path
        speed.start(servers)
        for name in servers.keys {
            #expect(!(await speed.rates(for: servers.filter { $0.key == name }, waitingUntil: .now + .seconds(30))).isEmpty)
        }
    }
    speed.carried(try #require(speed.rates(for: servers)["home"]) + 1, from: "home", home)
    let both = speed.rates(for: servers)
    #expect(both.count == 2)
    speed.carried(try #require(both.values.max()) * 2, from: "home", home)
    #expect(Array(speed.rates(for: servers).keys) == ["home"])
    speed.start(servers)
    #expect(!(await speed.rates(for: servers.filter { $0.key == "away" }, waitingUntil: .now + .seconds(30))).isEmpty)
    #expect(transport.requests.count == 5)
    speed.path = "cellular"
    #expect(speed.rates(for: servers).count == 2, "another network's stay")
}

@MainActor @Test func playCanStopWaitingWhileTheProbeContinues() async {
    let transport = SampleTransport(size: 100, stalls: true)
    let servers = ["home": client(transport)]
    let speed = ServerSpeed()
    speed.path = "wifi"
    speed.start(servers)
    let rates = await speed.rates(for: servers, waitingUntil: .now + .milliseconds(30))
    #expect(rates.isEmpty)
    #expect(!transport.didCancel)
    speed.path = "cellular"
}
