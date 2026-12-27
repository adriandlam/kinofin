import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

private func phoneServers() -> [SignedInServer] {
    ["one", "two"].map { id in SignedInServer(id: id, name: id == "one" ? "Bristol" : "Edinburgh", client: JellyfinClient(
        baseURL: URL(string: "https://\(id).example.com")!, identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"),
        token: "\(id)-token", userID: "\(id)-user", transport: FakeTransport { _ in (200, Data("true".utf8)) })) }
}

@MainActor @Suite struct ApproveLinkOnThePhoneTests {
    private func open(_ link: String) -> ApproveInbox {
        let inbox = ApproveInbox()
        inbox.open(URL(string: link)!, servers: phoneServers(), people: ["one": FirstRunPerson(id: "u", name: "alex")])
        return inbox
    }

    @Test func aGoodLinkAsksForEveryServerItNames() {
        let sheet = open("kinofin://approve?name=Living%20Room&kind=tv&code=one:123456&code=two:654321").sheet
        #expect(sheet?.presentation.question == "Sign in Living Room to Bristol and Edinburgh?")
        #expect(sheet?.presentation.glyph == DestinationPresentation.glyph(for: .tv) && sheet?.presentation.person.name == "alex")
    }

    @Test func aServerThisPhoneIsntOnIsLeftOutAndTheRestAsked() {
        let sheet = open("kinofin://approve?name=Living%20Room&kind=tv&code=one:123456&code=elsewhere:654321").sheet
        #expect(sheet?.presentation.rows.map(\.name) == ["Bristol"])
        #expect(sheet?.presentation.question == "Sign in Living Room to Bristol?")
    }

    @Test func onlyUnknownServersSaySoRatherThanAsk() {
        let sheet = open("kinofin://approve?name=Living%20Room&code=elsewhere:654321").sheet
        #expect(sheet?.presentation.unknownServer == true)
    }

    @Test func aMalformedOrUnknownLinkShowsNothing() {
        for link in ["kinofin://approve?name=TV", "kinofin://approve?name=TV&code=one:12345", "kinofin://approve?code=one:12345a",
            "kinofin://approve?code=123456", "kinofin://approves?code=one:123456", "kinofin://item/one/abc",
            "https://approve?code=one:123456", "kinofin://user@approve?code=one:123456", "kinofin://approve:8080?code=one:123456"] {
            #expect(open(link).sheet == nil, "\(link)")
        }
    }

    @Test func aServerThatFailsIsNamedInOneQuietLineAndTheOthersGoThrough() {
        var values = ApprovePresentation(name: "Living Room", kind: .tv, person: FirstRunPerson(id: "u", name: "alex"),
            rows: [.init(id: "one", name: "Bristol", code: "123456", outcome: .accepted),
                .init(id: "two", name: "Edinburgh", code: "654321", outcome: .unreachable)], phase: .failed)
        #expect(values.failureLine == "Signed in on Bristol. Can’t reach Edinburgh." && values.partial)
        #expect(values.question == "Sign in Living Room to Edinburgh?")
        values.rows[0].outcome = .rejected
        #expect(values.failureLine == "Bristol didn’t accept the code. Can’t reach Edinburgh." && !values.partial)
        #expect(values.question == "Sign in Living Room to Bristol and Edinburgh?")
        values.rows = values.rows.map { var row = $0; row.outcome = .accepted; return row }
        values.phase = .done
        #expect(values.failureLine == nil)
    }
}

@Suite struct SubtitleLookTests {
    @Test func eachChoiceMapsToHowTheLineIsDrawn() {
        let look = SubtitleLook(SubtitleStyle(size: .large, color: .yellow, background: .solid, edge: .outline, font: .serif))
        #expect(look.size == 0.047 && look.color == [1, 1, 1, 0] && look.background == [1, 0, 0, 0])
        #expect(look.outlined && !look.shadowed && look.font == .serif)
        let plain = SubtitleLook(SubtitleStyle())
        #expect(plain.size == 0.031 && plain.color == [1, 1, 1, 1] && plain.background == [0.5, 0, 0, 0] && !plain.outlined)
        #expect(SubtitleLook(SubtitleStyle(background: .none, edge: .dropShadow)).background == [0, 0, 0, 0])
        #expect(SubtitleLook(SubtitleStyle(edge: .dropShadow)).shadowed)
    }

    @Test func aLineIsNeverDrawnTooSmallToRead() {
        let look = SubtitleLook(SubtitleStyle(size: .small))
        #expect(look.points(pictureHeight: 200) == 13 && look.points(pictureHeight: 1000) == 26)
    }

    /// A 16:9 picture on an iPhone 17 Pro: 226 points tall in portrait, 402 in landscape. Extra Large used to come out
    /// at 15 in portrait, under the 18 an untouched style gets.
    @Test func aChosenSizeIsNeverSmallerThanTheDefaultOnAPhone() {
        func points(_ size: SubtitleStyle.Size, _ height: Double, custom: Bool = true) -> Double {
            SubtitleLook.touchPoints(size: size.height, pictureHeight: height, custom: custom)
        }
        #expect(SubtitleStyle.Size.allCases.map { points($0, 226) } == [14, 18, 23, 28])
        #expect(points(.medium, 226, custom: false) == 18 && points(.small, 226, custom: false) == 18)
        #expect(abs(points(.extraLarge, 402) - 33.6) < 0.1)
        for height in [167.0, 226, 402, 680] {
            let sizes = SubtitleStyle.Size.allCases.map { points($0, height) }
            #expect(zip(sizes, sizes.dropFirst()).allSatisfy { $0 < $1 }, "\(height): \(sizes)")
        }
    }

    @Test func changingOnePartStartsCustomFromTheSystemsStyle() {
        let system = SubtitleStyle(size: .large, color: .cyan)
        let changed = SettingsChoices.change(nil, system: system) { $0.edge = .outline }
        #expect(changed == SubtitleStyle(size: .large, color: .cyan, edge: .outline))
        #expect(SettingsChoices.change(changed, system: SubtitleStyle()) { $0.font = .monospaced }.size == .large)
        #expect(SettingsChoices.change(nil, system: system) { $0.size = .small }
            == SubtitleStyle(size: .small, color: .cyan))
    }
}

@Suite struct SettingsChoicesTests {
    @Test func rowsReadAsTheMacsDo() {
        #expect(SettingsChoices.seconds(0) == "Don’t Go Back" && SettingsChoices.seconds(8) == "8 seconds")
        #expect(SettingsChoices.qualityTitle(0) == "Original" && SettingsChoices.qualityTitle(-1) == "Original")
        #expect(SettingsChoices.qualityTitle(12_000_000) == "12 Mbps")
        #expect(SettingsChoices.languageTitle("", none: "Same as Audio") == "Same as Audio")
        #expect(SettingsChoices.onlyForeignTitle(audio: "") == "Only when the audio is in another language")
    }

    /// Jellyfin's codes for each language offered (its iso6392.txt), and all of them read as one language: a server
    /// writes any of these on a track, and is asked for subtitles with the one Settings keeps.
    @Test func everyLanguageOfferedIsOneTheServerKnows() {
        let jellyfin = """
            eng:en fra:fre:fr deu:ger:de spa:es ita:it por:pt:pt-br:pob nld:dut:nl swe:sv nor:no:nob:nno dan:da fin:fi pol:pl rus:ru jpn:ja
            kor:ko zho:chi:zh:zh-tw hin:hi ara:ar tur:tr heb:he ces:cze:cs ukr:uk ell:gre:el hun:hu ron:rum:ro tha:th vie:vi ind:id bul:bg
            hrv:hr srp:sr slk:slo:sk cat:ca msa:may:ms fas:per:fa tam:ta tel:te slv:sl est:et lav:lv lit:lt isl:ice:is bos:bs mkd:mac:mk
            sqi:alb:sq ben:bn mal:ml kan:kn mar:mr urd:ur
            """.split(whereSeparator: \.isWhitespace).map { $0.split(separator: ":").map(String.init) }
        #expect(jellyfin.count == SettingsChoices.languageCodes.count)
        for code in SettingsChoices.languageCodes {
            let forms = jellyfin.first { $0.contains(code) } ?? []
            #expect(Set(forms.map(TrackLabels.languageCode)).count == 1, "\(code)")
        }
        // Each under a name of its own, never its code.
        let names = SettingsChoices.languageCodes.map(TrackLabels.language)
        #expect(Set(names).count == names.count && Set(names).isDisjoint(with: SettingsChoices.languageCodes))
        #expect(SettingsChoices.sortedLanguageCodes(with: "").map(TrackLabels.language) == names.sorted())
    }

    /// Picking a track stores the code its server wrote. The Mac's picker then showed nothing chosen, and the iPhone's
    /// listed German twice.
    @Test(arguments: [("deu", "ger"), ("fra", "fre"), ("zho", "chi"), ("pt-br", "por"), ("pob", "por"), ("nob", "nor")])
    func aLanguagePickedOnATrackTakesItsOwnRow(stored: String, listed: String) {
        let codes = SettingsChoices.sortedLanguageCodes(with: stored)
        #expect(codes.contains(stored) && !codes.contains(listed) && codes.count == SettingsChoices.languageCodes.count)
        // One the list lacks is added to it.
        #expect(Set(SettingsChoices.sortedLanguageCodes(with: "swa")) == Set(SettingsChoices.languageCodes + ["swa"]))
    }

    @Test func posterSizeReadsAndSetsThePreviewColumns() {
        #expect([124.0, 148, 172].map(SettingsChoices.posterSizeTitle) == ["Small", "Medium", "Large"])
        #expect([124.0, 148, 172].map(SettingsChoices.phoneColumns) == [4, 3, 2])
    }

    @Test func seerrsRowSaysWhyNot() {
        #expect(ConnectionState.connected.title == "Connected" && ConnectionState.connected.tone == .good)
        #expect(ConnectionState.signedOut.title == "Signed Out" && ConnectionState.signedOut.tone == .warning)
        #expect(ConnectionState.keyRefused.title == "Key Refused" && ConnectionState.keyRefused.tone == .error)
        #expect(ConnectionState.notReachable.title == "Not Reachable" && ConnectionState.notReachable.tone == .error)
    }
}

@Suite struct TraktRulesTests {
    private let token = TraktToken(accessToken: "a", refreshToken: "r", expiresAt: Date.distantFuture, username: "alex")

    @Test func itsStates() {
        #expect(TraktRules.state(hasApp: false, token: token) == .unavailable)
        #expect(TraktRules.state(hasApp: true, token: nil) == .signedOut)
        #expect(TraktRules.state(hasApp: true, token: token) == .signedIn(username: "alex"))
    }

    @Test func scrobblingDependsOnThePlayingServersLinkForThisUser() {
        #expect(!TraktRules.scrobbles(pluginLinkedForUser: true))
        #expect(TraktRules.scrobbles(pluginLinkedForUser: false))
        #expect(TraktRules.scrobbles(pluginLinkedForUser: nil))
    }

    @Test func signInsAnswerIsReadDefensively() {
        #expect(TraktRules.code(from: URL(string: "kinofin://trakt?code=abc&state=s1")!, state: "s1") == .success("abc"))
        #expect(TraktRules.code(from: URL(string: "kinofin://trakt?code=abc&state=other")!, state: "s1")
            == .failure(.init(message: TraktRules.signInFailed)))
        #expect(TraktRules.code(from: URL(string: "kinofin://trakt?error=access_denied&state=other")!, state: "s1") == .failure(.init(message: "")))
    }

    @Test func aRatingIsFoundByAnyOfTheTitlesIDsAndReplaced() {
        var item = BaseItem(id: "m", name: "The Long Voyage", serverID: "s1", type: "Movie")
        item.providerIDs = ["Tmdb": "42"]
        let movie = MergedItem(id: "m", copies: [ItemCopy(serverID: "s1", item: item)])
        var ratings = [TraktRating(kind: .movie, ids: TraktIDs(tmdb: 42), rating: 6)]
        #expect(TraktRules.rating(movie, in: ratings) == 6)
        ratings = TraktRules.rated(ratings, kind: .movie, ids: TraktRules.ids(movie), 8)
        #expect(TraktRules.rating(movie, in: ratings) == 8 && ratings.count == 1)
        #expect(TraktRules.rating(movie, in: TraktRules.rated(ratings, kind: .movie, ids: TraktRules.ids(movie), nil)) == nil)
    }

    @Test func everyTraktRatingIsAHalfStarAndAFingerReachesEach() {
        #expect((1...10).map { TraktRules.starCount($0) }.prefix(3) == ["0.5 of 5 stars", "1 of 5 stars", "1.5 of 5 stars"])
        #expect(TraktRules.starCount(10) == "5 of 5 stars")
        // The middle of each half star, then a finger past either end.
        #expect((1...10).map { TraktRules.rating(at: (Double($0) - 0.5) / 10) } == Array(1...10))
        #expect(TraktRules.rating(at: -0.3) == 1 && TraktRules.rating(at: 1.4) == 10)
    }
}

@Suite struct SwitchUserTests {
    private func account(_ server: String, _ user: String) -> Account {
        Account(serverID: server, serverName: server == "s1" ? "Bristol" : "Edinburgh",
            baseURL: URL(string: "https://\(server).example.com")!, userID: "\(user)-\(server)", userName: user, primaryImageTag: nil)
    }

    @Test func eachPersonOnceWithTheirServersAndTheCurrentChecked() {
        let accounts = [account("s1", "alex"), account("s2", "Alex"), account("s1", "sam")]
        let people = SwitchUserPerson.people(accounts, current: "alex")
        #expect(people.map(\.name) == ["alex", "sam"] && people.map(\.servers) == ["Bristol and Edinburgh", "Bristol"])
        #expect(people.map(\.current) == [true, false])
    }
}
