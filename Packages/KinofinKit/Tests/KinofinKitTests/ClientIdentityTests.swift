import Foundation
@testable import KinofinKit
import Testing
#if os(iOS)
import UIKit
#endif

@Suite struct ClientIdentityTests {
    @MainActor @Test func theClientStringIdentifiesThePlatformAndTheMacKeepsItsName() {
        let identity = ClientIdentity(deviceID: "device", deviceName: "Den")
        #if os(iOS)
        let expected = UIDevice.current.userInterfaceIdiom == .pad ? "Kinofin iPad" : "Kinofin iPhone"
        #else
        let expected = "Kinofin"
        #endif
        #expect(identity.clientName == expected)
        #expect(identity.authorization(token: "token") ==
            #"MediaBrowser Client="\#(expected)", Device="Den", DeviceId="device", Version="\#(KinofinInfo.version)", Token="token""#)
    }
}
