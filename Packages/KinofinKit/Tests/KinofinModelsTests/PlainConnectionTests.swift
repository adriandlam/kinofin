import Foundation
import KinofinModels
import Testing

/// Where the password is typed, a server without encryption says so: the Mac, iPhone and iPad in the same words.
@Test func onlyAPlainConnectionIsPointedOut() {
    var values = FirstRunPresentation(step: .password, idiom: .phone)
    #expect(values.plainConnection == nil)
    values.serverURL = URL(string: "https://jellyfin.example.com")
    #expect(values.plainConnection == nil)
    values.serverURL = URL(string: "http://192.168.1.20:8096")
    #expect(values.plainConnection == "This connection isn’t encrypted: your password crosses the network as typed.")
}
