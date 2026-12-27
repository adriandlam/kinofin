import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

@Test func pictureBucketsCoverTheDisplayAndShareNearbySizes() {
    #expect(PictureSize.bucket(longSide: 165, scale: 3) == 512)
    #expect(PictureSize.bucket(longSide: 160, scale: 3) == 512)
    #expect(PictureSize.bucket(longSide: 430, scale: 3) == 1408)
    #expect(PictureSize.bucket(longSide: 0, scale: 3) == 0)
}

/// The player's Episodes, Up Next, the remote's strip and Now Playing cut their pictures to 16:9, and not each is a still:
/// a season's poster, a 4:3 frame, one as wide as a cinema's. Decoded for the box, two of them had fewer pixels than the
/// screen shows.
@Test(arguments: [(96, 3), (96, 2), (128, 3), (128, 2), (200, 3), (200, 2), (408, 3), (568, 2)] as [(Double, Double)])
func aPictureCutToAWideBoxHasEveryPixelDrawn(width: Double, scale: Double) {
    let longSide = PictureSize.bucket(longSide: PictureSize.longSide(cutToWidth: width), scale: scale)
    for shape in [2.0 / 3, 1, 4.0 / 3, 16.0 / 9, 2.39] {
        let (across, down) = (Double(longSide) * min(1, shape), Double(longSide) / max(1, shape))
        #expect(across >= width * scale && down >= width * scale * 9 / 16, "\(shape)")
    }
    // The large one is asked for at 1,280, and loses nothing of it on the largest iPhone and iPad.
    if width > 200 { #expect(longSide >= 1280) }
}

/// A view's picture comes by `TouchPictures.data`: from the disk if it is there, else in line with the others, and never
/// from a server known to be away. The players' stills were sent for by themselves, by every row that appeared, though
/// the show's page had just put them on the disk. `TouchAway` draws a Live Activity's thumbnail, which has two seconds.
@Test func noViewSendsForItsPictureByItself() throws {
    let offenders = try lines(in: "../../Sources/KinofinTouch", skipping: "TouchAway.swift") {
        $0.contains("transport.send(")
    }
    #expect(offenders.isEmpty, "\(offenders.joined(separator: "\n"))")
}

private func picture(_ kind: String = "Primary", width: Int = 600, tag: String = "tag=t&") -> URLRequest {
    var request = URLRequest(url: URL(string: "https://jellyfin.example.com/Items/i1/Images/\(kind)?\(tag)maxWidth=\(width)&quality=90")!)
    request.setValue("fake-test-token", forHTTPHeaderField: "Authorization")
    return request
}

/// Every cover was asked for at 600, 162 KB each, and most of it thrown away before it was drawn (2026-12-24).
@Test func aCoverIsAskedForAtTheSizeItIsDrawn() {
    let widths = stride(from: 128, through: 1408, by: 128).map { pixels in
        PictureSize.cover(picture(), pixels: pixels) == picture(width: 360) ? 360
            : PictureSize.cover(picture(), pixels: pixels) == picture(width: 440) ? 440
            : PictureSize.cover(picture(), pixels: pixels) == picture() ? 600 : 0
    }
    #expect(widths == [360, 360, 360, 360, 440, 600, 600, 600, 600, 600, 600])
    // Never fewer pixels than the poster is decoded to, up to what 600 can fill: two thirds of the long side.
    for (pixels, width) in zip(stride(from: 128, through: 896, by: 128), widths) { #expect(width * 3 >= pixels * 2) }
    // The poster of an episode's season has no tag.
    #expect(PictureSize.cover(picture(tag: ""), pixels: 512) == picture(width: 360, tag: ""))
}

@Test func otherPicturesAreAskedForAsTheyWere() {
    let seerr = URLRequest(url: URL(string: "https://image.tmdb.org/t/p/w600_and_h900/poster.jpg")!)
    for request in [picture("Backdrop"), picture("Backdrop", width: 1600), picture("Logo", width: 720), picture(width: 800),
        picture(width: 360), picture(width: 240), seerr] {
        #expect(PictureSize.cover(request, pixels: 384) == request)
    }
    for request in [picture("Backdrop"), picture(width: 800), seerr] {
        #expect(PictureSize.covers(request, larger: true).isEmpty && PictureSize.covers(request, larger: false).isEmpty)
    }
}

@Test func theOtherSizesOfACoverComeNearestFirst() {
    #expect(PictureSize.covers(picture(width: 360), larger: true) == [picture(width: 440), picture()])
    #expect(PictureSize.covers(picture(width: 440), larger: true) == [picture()])
    #expect(PictureSize.covers(picture(), larger: true).isEmpty)
    #expect(PictureSize.covers(picture(), larger: false) == [picture(width: 440), picture(width: 360)])
}

/// Drawn larger in Settings and in some grids, a cover came up grey while it lay on the device smaller (2026-12-24).
@Test func aCoverStandsOnTheNearestSmallerOneUntilItsOwnIsIn() {
    func standIn(_ request: URLRequest, kept widths: [Int]) -> Data? {
        PictureSize.standIn(request) { asked in widths.first { picture(width: $0) == asked }.map { Data("\($0)".utf8) } }
    }
    #expect(standIn(picture(), kept: [360, 440]) == Data("440".utf8))
    #expect(standIn(picture(), kept: [360]) == Data("360".utf8))
    // Its own is here, or a larger one that serves for it: that comes as fast, and nothing is drawn twice.
    #expect(standIn(picture(width: 440), kept: [360, 440]) == nil && standIn(picture(width: 440), kept: [360, 600]) == nil)
    #expect(standIn(picture(width: 360), kept: [440, 600]) == nil && standIn(picture(width: 800), kept: [360, 440, 600]) == nil)
}

private func server(_ id: String) -> SignedInServer {
    SignedInServer(id: id, name: "Bristol", client: JellyfinClient(baseURL: URL(string: "https://jellyfin.example.com")!,
        identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), transport: FakeTransport { _ in (500, Data()) }))
}

/// As the server sends it: `shape` is its picture's width for its height.
private func copy(_ id: String, on server: String = "s1", type: String = "Movie", shape: Double?) throws -> ItemCopy {
    let ratio = shape.map { #","PrimaryImageAspectRatio":\#($0)"# } ?? ""
    let sent = #"{"Id":"\#(id)","Name":"Harbour","ServerId":"\#(server)","Type":"\#(type)","ImageTags":{"Primary":"t"}\#(ratio)}"#
    return ItemCopy(serverID: server, item: try JSONDecoder().decode(BaseItem.self, from: Data(sent.utf8)))
}

/// A frame of a video, an episode or a film with no poster, a square, a playlist's cover and a folder's picture aren't
/// two wide by three high: at a poster's steps they would come out softer than they were. At one size on every screen,
/// one file serves them all.
@Test(arguments: [("Movie", nil, 600), ("Movie", 0.667, 600), ("Movie", 1, 800), ("Movie", 1.778, 800), ("Series", 0.68, 600),
    ("Season", nil, 600), ("BoxSet", 1.778, 800), ("Video", 1.778, 800), ("MusicVideo", nil, 800), ("Playlist", 1, 800),
    ("Folder", nil, 800), ("Episode", 1.778, 800)] as [(String, Double?, Int)])
func onlyPostersAreAskedForSmaller(type: String, shape: Double?, width: Int) throws {
    let item = MergedItem(id: "i1", copies: [try copy("i1", type: type, shape: shape)])
    let servers = [server("s1")]
    var asked = [LibraryPoster(item, servers: servers, down: []).picture, HomeTile(item: item, landscape: false, servers: servers).picture]
    // On a wide tile and in Search an episode has its show's poster, or its still at the still's own size.
    if type != "Episode" { asked += [HomeTile(item: item, landscape: true, servers: servers).poster, SearchTitleRow(item, servers: servers).picture] }
    #expect(asked.allSatisfy { $0?.url == picture(width: width).url })
}

/// Two servers can hold different pictures of one film.
@Test func theShapeIsThatOfThePictureUsed() throws {
    let item = MergedItem(id: "i1", copies: [try copy("i1", shape: 0.667), try copy("i2", on: "s2", shape: 1.778)])
    let widths = [Set<String>(), ["s1"]].map { down in
        LibraryPoster(item, servers: [server("s1"), server("s2")], down: down).picture?.url?.absoluteString
            .components(separatedBy: "maxWidth=").last?.prefix(3)
    }
    #expect(widths == ["600", "800"])
}
