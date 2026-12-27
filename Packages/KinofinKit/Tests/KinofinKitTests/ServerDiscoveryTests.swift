import Foundation
import Testing

@testable import KinofinKit

@Test func parsesReply() {
    let reply = Data(#"{"Address":"http://192.168.1.20:8096","Id":"abc","Name":"Example","EndpointAddress":null}"#.utf8)
    #expect(
        ServerDiscovery.parse(reply)
            == DiscoveredServer(id: "abc", name: "Example", address: URL(string: "http://192.168.1.20:8096")!))
}

/// A server in Docker can name its container's address, which nothing outside its host reaches: where the reply came
/// from is asked first. A name somebody gave it is asked before that.
@Test func repliesKeepWhereTheyCameFrom() {
    func asked(_ address: String, from sender: String = "192.168.1.20") -> [String?] {
        let reply = Data(#"{"Address":"\#(address)","Id":"abc","Name":"Example"}"#.utf8)
        let server = ServerDiscovery.parse(reply, from: sender)
        return [server?.address.absoluteString, server?.fallback?.absoluteString]
    }
    #expect(asked("http://172.17.0.2:8096/jf") == ["http://192.168.1.20:8096/jf", "http://172.17.0.2:8096/jf"])
    #expect(asked("http://[fd00::2]:8096") == ["http://192.168.1.20:8096", "http://[fd00::2]:8096"])
    #expect(asked("http://nas.example.com:8096") == ["http://nas.example.com:8096", "http://192.168.1.20:8096"])
    #expect(asked("http://192.168.1.20:8096") == ["http://192.168.1.20:8096", nil])
    // A published https address is for its own name: its certificate wouldn't match another.
    #expect(asked("https://jellyfin.example.com") == ["https://jellyfin.example.com", nil])
}

/// Jellyfin passes on the address its owner published as it was typed, and people type it without "http://". It can
/// mean https too: a server with a certificate of its own speaks nothing else at that port, and tapped it didn't answer.
@Test func aPublishedAddressCanLackItsScheme() {
    func asked(_ published: String) -> [String?] {
        let reply = Data(#"{"Address":"\#(published)","Id":"abc","Name":"Example"}"#.utf8)
        let server = ServerDiscovery.parse(reply, from: "192.168.1.20")
        return [server?.address.absoluteString, server?.fallback?.absoluteString]
    }
    #expect(asked("192.168.1.20:8920") == ["http://192.168.1.20:8920", "https://192.168.1.20:8920"])
    #expect(asked("192.168.1.20") == ["http://192.168.1.20:8096", "https://192.168.1.20"])
    #expect(asked("http://192.168.1.20:8920") == ["http://192.168.1.20:8920", nil])
    #expect(asked("https://192.168.1.20:8920") == ["https://192.168.1.20:8920", nil])
    #expect(asked("jellyfin.example.com") == ["https://jellyfin.example.com", nil])
}

@Test func rejectsGarbage() {
    #expect(ServerDiscovery.parse(Data("hello".utf8)) == nil)
    #expect(ServerDiscovery.parse(Data(#"{"Address":"","Id":"abc","Name":"x"}"#.utf8)) == nil)
}

@Test func deduplicatesByID() {
    let a = DiscoveredServer(id: "abc", name: "First", address: URL(string: "http://192.168.1.20:8096")!)
    let b = DiscoveredServer(id: "abc", name: "Second", address: URL(string: "http://10.0.0.5:8096")!)
    let c = DiscoveredServer(id: "def", name: "Other", address: URL(string: "http://10.0.0.6:8096")!)
    #expect(ServerDiscovery.unique([a, b, c]) == [a, c])
}
