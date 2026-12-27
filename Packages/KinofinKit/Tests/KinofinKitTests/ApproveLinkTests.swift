import Foundation
import KinofinKit
import Testing

@Suite struct ApproveLinkTests {
    private func link(_ query: String) throws -> ApproveLink {
        try #require(ApproveLink(url: URL(string: "kinofin://approve?" + query)!, signedInServerIDs: ["one", "two"]))
    }

    @Test func aGoodLinkRoundTripsThroughTheBuilder() throws {
        let value = try link("name=Living%20Room&kind=tv&code=one:123456&code=two:654321")
        #expect(value.name == "Living Room" && value.kind == .tv)
        #expect(value.codes.map(\.serverID) == ["one", "two"])
        #expect(value.url.scheme == "kinofin")
        #expect(ApproveLink(url: value.url, signedInServerIDs: ["one", "two"]) == value)
    }

    @Test func onlySignedInServersAndSixASCIIDigitsSurvive() throws {
        #expect(try link("code=one:123456&code=unknown:654321&code=two:111111").codes.map(\.serverID) == ["one", "two"])
        for code in ["12345", "12345a", "１２３４５６", "1234567"] {
            let value = ApproveLink(name: nil, kind: nil, codes: [])
            #expect(ApproveLink.Code(serverID: "one", value: code) == nil)
            #expect(value.name == "another device")
            #expect(try link("code=one:" + code.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!).codes.isEmpty)
        }
    }

    @Test func namesArePlainBoundedTextAndUnknownKindsHaveNoKind() throws {
        #expect(try link("name=%20Living%0ARoom%09%20&kind=spaceship").name == "LivingRoom")
        #expect(try link("name=" + String(repeating: "a", count: 200)).name == String(repeating: "a", count: 40))
        #expect(try link("name=%0A%09").name == "another device")
        #expect(try link("kind=spaceship").kind == nil)
    }

    @Test func theFirstDuplicateWinsEvenWhenItsCodeIsInvalid() throws {
        #expect(try link("code=one:123456&code=one:654321").codes.map(\.value) == ["123456"])
        #expect(try link("code=one:12345&code=one:654321").codes.isEmpty)
        #expect(try link("").codes.isEmpty)
    }

    @Test func otherHostsKeepTheirExistingLinkMeaning() throws {
        let url = try #require(URL(string: "kinofin://item/one/movie"))
        #expect(ApproveLink(url: url, signedInServerIDs: ["one"]) == nil)
        #expect(KinofinLink(url: url)?.itemID == "movie")
        #expect(ApproveLink(url: URL(string: "https://approve?code=one:123456")!, signedInServerIDs: ["one"]) == nil)
    }
}
