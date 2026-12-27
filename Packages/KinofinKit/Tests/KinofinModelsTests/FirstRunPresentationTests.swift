import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

@Suite struct FirstRunPresentationTests {
    @Test func oneServerInvitesAnotherAndTwoOrThreeNameTheCombinedLibrary() {
        #expect(FirstRunPresentation.signedInLede(["Bristol"]) == "Add another Jellyfin server and both appear as one library.")
        #expect(FirstRunPresentation.signedInLede(["Bristol", "Edinburgh"]) == "Bristol and Edinburgh appear as one library.")
        #expect(FirstRunPresentation.signedInLede(["Bristol", "Edinburgh", "London"]) == "Your 3 servers appear as one library.")
    }

    @Test func serverLabelsUseOnlyTheHostAndAnExplicitPort() {
        #expect(FirstRunPresentation.serverLabel(URL(string: "https://jellyfin.example.com")) == "jellyfin.example.com")
        #expect(FirstRunPresentation.serverLabel(URL(string: "http://bristol.local:8096/jellyfin")) == "bristol.local:8096")
        #expect(FirstRunPresentation.serverLabel(URL(string: "https://jellyfin.example.com:443")) == "jellyfin.example.com:443")
        #expect(FirstRunPresentation.serverLabel(nil) == "")
        #expect(FirstRunPresentation.serverLabel(URL(string: "relative")) == "")
    }

    @Test func aLocalSignInOffersTheAwayAddressBeforeTheCombinedLibraryLede() {
        var values = FirstRunPresentation(step: .signedIn, idiom: .phone)
        let bristol = FirstRunServer(id: "s1", name: "Bristol", url: URL(string: "http://bristol.local:8096/jellyfin")!)
        values.serverURL = bristol.url
        values.servers = [bristol, FirstRunServer(id: "s2", name: "Edinburgh", url: URL(string: "https://jellyfin.example.com")!)]
        #expect(bristol.address == "bristol.local:8096" && bristol.url.path() == "/jellyfin")
        values.needsAwayAddress = true
        #expect(values.lede == "bristol.local:8096 only works on this network.")
        values.needsAwayAddress = false
        #expect(values.lede == "Bristol and Edinburgh appear as one library.")
    }

    @MainActor @Test func thePresentationCarriesTheModelsAwayAddressStateAndClearsItAfterAddingOne() async throws {
        let (model, _) = await portraitModel(address: "http://192.168.1.20:8096")
        model.username = "alex"
        await model.next()
        model.password = "secret"
        await model.next()
        let local = FirstRunPresentation(model: model, servers: [], idiom: .phone)
        #expect(local.needsAwayAddress && local.lede == "192.168.1.20:8096 only works on this network.")
        #expect(model.serverLabel == FirstRunPresentation.serverLabel(model.serverURL))
        model.addAwayAddress()
        model.address = "https://away.example.com"
        await model.next()
        let away = FirstRunPresentation(model: model, servers: [], idiom: .phone)
        #expect(model.step == .signedIn && !away.needsAwayAddress)
        #expect(away.lede == "Add another Jellyfin server and both appear as one library.")
    }

    @Test func theAwayAddressStepNamesTheServerOrUsesTheMacsFallbackAndPlaceholder() {
        var values = FirstRunPresentation(step: .awayAddress, idiom: .phone)
        #expect(values.lede == "The address that reaches this server from anywhere.")
        #expect(values.addressPlaceholder == "jellyfin.example.com")
        values.serverName = "Bristol"
        #expect(values.lede == "The address that reaches Bristol from anywhere.")
        let address = FirstRunPresentation(step: .enterAddress, idiom: .phone)
        #expect(address.addressPlaceholder == "192.168.1.20:8096")
        #expect(address.lede == "The address of your Jellyfin server.")
        #expect(FirstRunPresentation.welcomeFeatures(.phone).map(\.title) == ["One Library", "Plays the Original", "Picks Up Where You Left Off"])
    }

    @Test func quickConnectGroupsSixDigitsAndSpeaksEachDigitIncludingZero() {
        #expect(FirstRunPresentation.groupedCode("123456") == "123 456")
        #expect(FirstRunPresentation.groupedCode("001234") == "001 234")
        #expect(FirstRunPresentation.spokenCode("001234") == "0 0 1 2 3 4")
        #expect(FirstRunPresentation.groupedCode("1234") == "1234")
        #expect(FirstRunPresentation.spokenCode("") == "")
    }

    @Test func theWelcomeCopyNamesTheDevice() {
        #expect(FirstRunPresentation.devicePhrase(.phone) == "this iPhone")
        #expect(FirstRunPresentation.devicePhrase(.pad) == "this iPad")
        #expect(FirstRunPresentation.devicePhrase(.mac) == "this Mac")
        #expect(FirstRunPresentation.welcomeFeatures(.phone)[1].detail == "Files play as they are whenever this iPhone can, so they start fast and look their best.")
        #expect(FirstRunPresentation.welcomeFeatures(.pad)[1].detail == "Files play as they are whenever this iPad can, so they start fast and look their best.")
        let macDetail = FirstRunPresentation.welcomeFeatures(.mac)[1].detail
        #expect(macDetail == "Files play as they are whenever this Mac can, so they start fast and look their best.")
    }

    @Test func theOwnerAndEveryoneBeforeAnOwnerIsKnownAreBlue() {
        #expect(ProfileFaceAppearance.faceColourIndex(name: "Alex", owner: nil, paletteCount: 11) == 0)
        #expect(ProfileFaceAppearance.faceColourIndex(name: "Alex", owner: " ", paletteCount: 11) == 0)
        #expect(ProfileFaceAppearance.faceColourIndex(name: " alex ", owner: "ALEX", paletteCount: 11) == 0)
    }

    /// The eyes land on whole pixels with even margins, at the sidebar's 24 pt on a 1x display as at first run's 64 pt
    /// on a 2x one: off the grid, the 24 pt ones came out thinner and further apart than first run's (owner,
    /// 2026-12-05).
    @Test func eyesSitOnWholePixels() {
        for (size, scale) in [(CGFloat(24), CGFloat(1)), (24, 2), (16, 2), (64, 2), (64, 1), (104, 2)] {
            let eyes = ProfileFaceAppearance.eyes(size: size, scale: scale)
            let px = (width: eyes.width * scale, height: eyes.height * scale, gap: eyes.gap * scale)
            #expect(px.width == px.width.rounded() && px.height == px.height.rounded() && px.gap == px.gap.rounded())
            let across = size * scale - (2 * px.width + px.gap), down = size * scale - px.height
            #expect(across.truncatingRemainder(dividingBy: 2) == 0 && down.truncatingRemainder(dividingBy: 2) == 0, "\(size)@\(scale)x")
            // Within a pixel of the drawn proportions.
            #expect(abs(px.width - size * scale * 0.12) <= 1 && abs(px.height - size * scale * 0.275) <= 1 && abs(px.gap - size * scale * 0.10) <= 1)
        }
        let small = ProfileFaceAppearance.eyes(size: 24, scale: 1)
        #expect(small.width == 3 && small.height == 6 && small.gap == 2)
    }

    @Test func otherFacesUseTheMacsStableCaseInsensitiveNameHash() {
        #expect(ProfileFaceAppearance.faceColourIndex(name: "Robin", owner: "Alex", paletteCount: 11) == 10)
        #expect(ProfileFaceAppearance.faceColourIndex(name: " robin ", owner: "Alex", paletteCount: 11) == 10)
        #expect(ProfileFaceAppearance.faceColourIndex(name: "Sam", owner: "Alex", paletteCount: 11) == 7)
        #expect(ProfileFaceAppearance.faceColourIndex(name: "Zoë", owner: "Alex", paletteCount: 11) == 3)
    }

    @MainActor @Test func aPublicPortraitDoesNotReceiveASavedTokenJustBecauseTheServerIDMatches() async throws {
        let (model, client) = await portraitModel()
        let saved = SignedInServer(id: "s1", name: "Bristol", client: client)
        let values = FirstRunPresentation(model: model, servers: [saved], idiom: .phone)
        let request = try #require(values.users.first?.picture)
        #expect(request.url?.host() == "login.example.com")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @MainActor @Test func aSignedInPortraitUsesOnlyThatUsersClientAtThatAddressAndResetsForAnotherServer() async throws {
        let (model, client) = await portraitModel()
        model.username = "alex"
        await model.next()
        model.password = "secret"
        await model.next()
        let account = try #require(model.signedInAccount)
        let current = JellyfinClient(baseURL: account.baseURL, identity: client.identity, token: "new-token", userID: account.userID,
            transport: FakeTransport { _ in (404, Data()) })
        let values = FirstRunPresentation(model: model, servers: [SignedInServer(id: "s1", name: "Bristol", client: current)], idiom: .phone)
        let request = try #require(values.person.picture)
        #expect(request.value(forHTTPHeaderField: "Authorization") == current.identity.authorization(token: "new-token"))
        let old = FirstRunPresentation(model: model, servers: [SignedInServer(id: "s1", name: "Bristol", client: client)], idiom: .phone)
        #expect(old.person.picture?.value(forHTTPHeaderField: "Authorization") == nil)
        model.addAnotherServer()
        #expect(model.signedInAccount == nil)
    }

    @Test func thePhoneTitlesAndQuickConnectLedeFollowTheMockup() {
        #expect(FirstRunPresentation(step: .welcome, idiom: .phone).title == "Welcome to Kinofin")
        #expect(FirstRunPresentation(step: .enterAddress, idiom: .phone).title == "Enter an Address")
        #expect(FirstRunPresentation(step: .username, idiom: .phone).title == "Sign In")
        #expect(FirstRunPresentation(step: .quickConnect, idiom: .phone).lede == "Enter this code on another device, or authorize it in the browser.")
        // Where a QR code stands beside the code, the words say what it is for.
        #expect(FirstRunPresentation(step: .quickConnect, idiom: .pad).lede == FirstRunPresentation.scanLede)
        var signedIn = FirstRunPresentation(step: .signedIn, idiom: .phone)
        signedIn.person = FirstRunPerson(id: "alex", name: "Alex")
        #expect(signedIn.title == "Signed In as Alex")
        #expect(signedIn.providerAction == nil)
        signedIn.provider = "Pocket ID"
        #expect(signedIn.providerAction == "Sign In with Pocket ID")
    }

    @Test func theAddServerSheetUsesTheSameTitlesAndButtonsOnBothApps() {
        let titles = [FirstRunModel.Step.chooseServer, .enterAddress, .username, .password, .quickConnect, .signedIn, .awayAddress]
            .map { FirstRunPresentation.sheetTitle($0) }
        #expect(titles == ["Add Server", "Add Server", "Sign In", "Sign In", "Quick Connect", "Signed In", "Away from Home"])
        #expect(FirstRunPresentation.sheetTitle(.quickConnect, provider: "Pocket ID") == "Sign In with Pocket ID")
        let confirms = [FirstRunModel.Step.chooseServer, .enterAddress, .username, .quickConnect, .signedIn, .awayAddress]
            .map { FirstRunPresentation.sheetConfirm($0) }
        #expect(confirms == ["Continue", "Continue", "Sign In", nil, "Done", "Add"])
        var values = FirstRunPresentation(step: .quickConnect, idiom: .phone)
        values.provider = "Pocket ID"
        #expect(values.sheetTitle == "Quick Connect")
        values.viaSSO = true
        #expect(values.sheetTitle == "Sign In with Pocket ID")
        // Its own page is named the same, and says what the two pages that open ask for.
        #expect(values.title == "Sign In with Pocket ID")
        #expect(values.lede == "Sign in on the first page, then close it. On the second, choose Authorize.")
    }

    /// The sheet's one Sign In page sends the name and password together, then stays open on Signed In: only Done
    /// finishes, so the iPhone's sheet shows the page the Mac's does instead of closing as the sign-in lands.
    @MainActor @Test func oneSignInPageSubmitsBothFieldsAndDoneOffersTheAwayAddressBeforeFinishing() async throws {
        let transport = FakeTransport { request in
            switch request.url?.path {
            case "/System/Info/Public": (200, Fixture.data("public-info.json"))
            case "/Users/AuthenticateByName": (200, Fixture.data("auth.json"))
            default: (404, Data())
            }
        }
        var finishes = 0
        let suite = "kinofin-tests-\(UUID().uuidString)"
        let model = FirstRunModel(start: .enterAddress, identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"),
            transport: transport, prefs: Preferences(defaults: try #require(testDefaults(suiteName: suite))),
            discover: nil, sleep: { _ in }, signedIn: { _, _ in }, finish: { finishes += 1 },
            openSignInPage: { _ in fatalError("No SSO page in this test") })
        model.address = "http://192.168.1.20:8096"
        await model.next()
        #expect(model.step == .username)
        model.username = "alex"
        model.password = "secret"
        await model.submitCredentials()
        let sent = try #require(transport.requests.last { $0.url?.path == "/Users/AuthenticateByName" }?.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: sent) as? [String: String])
        #expect(body == ["Username": "alex", "Pw": "secret"])
        #expect(model.step == .signedIn && finishes == 0)
        let done = FirstRunPresentation(model: model, servers: [], idiom: .phone)
        #expect(done.sheetTitle == "Signed In" && done.sheetConfirm == "Done")
        #expect(done.offersAwayAddress && done.lede == FirstRunPresentation.homeOnly("192.168.1.20:8096"))
        model.addAwayAddress()
        #expect(!FirstRunPresentation(model: model, servers: [], idiom: .phone).offersAwayAddress)
        model.back()
        await model.next()
        #expect(finishes == 1)
    }
}

@MainActor private func portraitModel(address: String = "https://login.example.com") async -> (FirstRunModel, JellyfinClient) {
    let transport = FakeTransport { request in
        switch request.url?.path {
        case "/System/Info/Public": (200, Fixture.data("public-info.json"))
        case "/Users/Public": (200, Fixture.data("public-users.json"))
        case "/Users/AuthenticateByName": (200, Fixture.data("auth.json"))
        default: (404, Data())
        }
    }
    let identity = ClientIdentity(deviceID: "phone", deviceName: "Phone")
    let model = FirstRunModel(start: .enterAddress, identity: identity, transport: transport,
        prefs: Preferences(defaults: testDefaults(suiteName: "first-run-\(UUID())")!),
        discover: nil, sleep: { _ in }, signedIn: { _, _ in }, finish: {},
        openSignInPage: { _ in fatalError("No SSO page in this test") })
    model.address = address
    await model.next()
    let saved = JellyfinClient(baseURL: URL(string: "https://saved.example.com")!, identity: identity,
        token: "saved-token", userID: "u1", transport: transport)
    return (model, saved)
}
