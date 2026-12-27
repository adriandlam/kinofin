import Dispatch
import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit

/// "192.168.1.20" as the search counts.
private func number(_ address: String) -> UInt32 {
    address.split(separator: ".").reduce(0) { $0 << 8 | UInt32($1)! }
}

private func network(_ own: String, _ bits: UInt32) -> (own: UInt32, mask: UInt32) {
    (number(own), ~0 << (32 - bits))
}

/// Whom the search asks. Nothing here is sent anywhere.
@Suite struct ServerDiscoveryNetworkTests {
    @Test func everybodyElseOnTheNetworkIsAsked() {
        let home = ServerDiscovery.neighbors(on: [network("192.168.1.20", 24)])
        #expect(home.count == 253 && !home.contains(number("192.168.1.20")))
        #expect(home.first == number("192.168.1.1") && home.last == number("192.168.1.254"))
        let half = ServerDiscovery.neighbors(on: [network("192.168.1.200", 25)])
        #expect(half.count == 125 && !half.contains(number("192.168.1.200")))
        #expect(half.first == number("192.168.1.129") && half.last == number("192.168.1.254"))
        #expect(ServerDiscovery.neighbors(on: [network("10.0.0.1", 30)]) == [number("10.0.0.2")])
        // One that ends with the device itself.
        #expect(ServerDiscovery.neighbors(on: [network("10.0.0.1", 32)]).isEmpty)
        #expect(ServerDiscovery.neighbors(on: []).isEmpty)
    }

    @Test func inALargeNetworkTheNearestAreAsked() {
        let office = ServerDiscovery.neighbors(on: [network("10.20.30.40", 16)])
        #expect(office == ServerDiscovery.neighbors(on: [network("10.20.30.40", 24)]) && office.count == 253)
    }

    /// Wi-Fi and a cable: both networks, or one network twice.
    @Test func twoNetworksAreAskedAndNobodyTwice() {
        let two = ServerDiscovery.neighbors(on: [network("192.168.1.20", 24), network("10.0.0.5", 24)])
        #expect(two.count == 506 && two.contains(number("192.168.1.1")) && two.contains(number("10.0.0.1")))
        let same = ServerDiscovery.neighbors(on: [network("192.168.1.20", 24), network("192.168.1.21", 24)])
        #expect(same.count == 252 && Set(same).count == 252)
        #expect(!same.contains(number("192.168.1.20")) && !same.contains(number("192.168.1.21")))
    }

    /// With the local network not allowed, a question to the DNS server still goes out, and at home that is the router.
    /// One dead address among many is no refusal, and neither is a network that is gone.
    @Test func refusedIsWhenHardlyAnythingGotThrough() {
        #expect(ServerDiscovery.wasRefused(Array(repeating: EHOSTUNREACH, count: 253)))
        #expect(ServerDiscovery.wasRefused([0] + Array(repeating: EHOSTUNREACH, count: 252)))
        #expect(!ServerDiscovery.wasRefused([EHOSTUNREACH, EHOSTDOWN] + Array(repeating: 0, count: 251)))
        #expect(!ServerDiscovery.wasRefused(Array(repeating: ENETUNREACH, count: 253)))
        #expect(!ServerDiscovery.wasRefused([]))
    }
}

/// A Jellyfin as far as the search can tell, for this machine alone: it listens at 127.0.0.1 and answers `reply`.
private final class StandIn: Sendable {
    let port: UInt16
    let questions = Locked<[String]>([])
    private let source: any DispatchSourceRead

    init(_ reply: String? = nil) throws {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        try #require(fd >= 0)
        var own = sockaddr_in()
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        own.sin_len = UInt8(size)
        own.sin_family = sa_family_t(AF_INET)
        own.sin_addr.s_addr = StandIn.address.bigEndian
        let bound = withUnsafeMutablePointer(to: &own) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, size) == 0 && getsockname(fd, $0, &size) == 0
            }
        }
        try #require(bound)
        port = UInt16(bigEndian: own.sin_port)
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global())
        source.setEventHandler { [questions] in
            var buffer = [UInt8](repeating: 0, count: 512)
            var asker = sockaddr_in()
            var size = socklen_t(MemoryLayout<sockaddr_in>.size)
            withUnsafeMutablePointer(to: &asker) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { asker in
                    let count = recvfrom(fd, &buffer, buffer.count, 0, asker, &size)
                    guard count > 0 else { return }
                    questions.value.append(String(decoding: buffer.prefix(count), as: UTF8.self))
                    guard let reply else { return }
                    let bytes = Array(reply.utf8)
                    sendto(fd, bytes, bytes.count, 0, asker, size)
                }
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
    }

    deinit { source.cancel() }

    static let address = number("127.0.0.1")
}

@Suite struct ServerDiscoveryAskingTests {
    /// Asked a second time, for when the first was lost.
    @Test(.timeLimit(.minutes(1))) func aServerAnswersAQuestionToItsOwnAddress() async throws {
        let bristol = try StandIn(#"{"Address":"http://172.17.0.2:8096","Id":"b","Name":"Bristol"}"#)
        let found = try #require(ServerDiscovery.ask([StandIn.address], port: bristol.port, for: .seconds(1)))
        #expect(
            ServerDiscovery.unique(found) == [
                DiscoveredServer(
                    id: "b", name: "Bristol", address: URL(string: "http://127.0.0.1:8096")!,
                    fallback: URL(string: "http://172.17.0.2:8096")!)
            ])
        while bristol.questions.value.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(bristol.questions.value == ["Who is JellyfinServer?", "Who is JellyfinServer?"])
    }

    /// Told of with its reply, not when the time is up: that can be the whole of the wait for the first row.
    @Test(.timeLimit(.minutes(1))) func aServerIsToldOfAsItAnswers() async throws {
        let bristol = try StandIn(#"{"Address":"http://192.168.1.20:8096","Id":"b","Name":"Bristol"}"#)
        let heard = Locked<[DiscoveredServer]>([])
        let search = Task.detached { [port = bristol.port] in
            ServerDiscovery.ask([StandIn.address], port: port, for: .seconds(600)) { heard.value.append($0) }
        }
        while heard.value.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        search.cancel()
        #expect(await search.value == heard.value)
    }

    @Test func silenceIsNobodyThereAndNoRefusal() throws {
        let other = try StandIn()
        #expect(ServerDiscovery.ask([StandIn.address], port: other.port, for: .milliseconds(200)) == [])
        // On no network there is nobody to wait for.
        let began = ContinuousClock.now
        #expect(ServerDiscovery.ask([], for: .seconds(30)) == [])
        #expect(ContinuousClock.now - began < .seconds(10))
    }

    /// Leaving the page or the app cancels the search, and the rest of its time is not waited out.
    @Test(.timeLimit(.minutes(1))) func itStopsWithItsTask() async throws {
        let other = try StandIn()
        let search = Task.detached { [port = other.port] in
            ServerDiscovery.ask([StandIn.address], port: port, for: .seconds(600))
        }
        while other.questions.value.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        search.cancel()
        #expect(await search.value == [])
        #expect(other.questions.value.count == 1)
    }
}
