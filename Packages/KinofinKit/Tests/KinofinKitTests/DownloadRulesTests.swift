import Foundation
import KinofinKit
import Testing

@Test func downloadStatusDeterminesWhetherToWaitOrStop() {
    let cases: [(Int, DownloadResponse.Rejection?)] = [
        (200, nil), (206, nil), (0, .stop(.cantDownload)), (204, .stop(.cantDownload)),
        (302, .stop(.cantDownload)), (400, .stop(.cantDownload)), (401, .stop(.signIn)),
        (403, .stop(.forbidden)), (404, .stop(.gone)), (416, .stop(.cantDownload)),
        (408, .wait(.unreachable)), (429, .wait(.unreachable)), (500, .wait(.unreachable)), (503, .wait(.unreachable)),
    ]
    for (status, expected) in cases {
        #expect(DownloadResponse.rejection(status: status) == expected, "HTTP \(status)")
    }
}

@Test func theResponseMustContainTheWholeMediaFile() throws {
    let url = try #require(URL(string: "https://home.invalid/file"))
    let cases: [(Int, [String: String], Int64?, DownloadResponse.Rejection?)] = [
        (200, ["Content-Length": "100"], 100, nil),
        (200, ["Content-Length": "100"], 80, .stop(.cantDownload)),
        (200, ["Content-Length": "100"], 101, .stop(.cantDownload)),
        (200, [:], 100, nil),
        (200, [:], 0, .stop(.cantDownload)),
        (200, ["Content-Type": "Text/HTML; charset=utf-8"], nil, .wait(.unreachable)),
        (200, ["Content-Type": "text/html"], 100, .wait(.unreachable)),
        (206, ["Content-Type": "text/html"], 100, .wait(.unreachable)),
        (200, ["Content-Type": "text/plain"], nil, .stop(.cantDownload)),
        (200, ["Content-Type": "application/problem+json"], nil, .stop(.cantDownload)),
        (200, ["Content-Type": "application/problem+xml"], 100, .stop(.cantDownload)),
        (403, ["Content-Type": "text/html"], 100, .stop(.forbidden)),
        (503, ["Content-Type": "application/json"], 100, .wait(.unreachable)),
        (206, ["Content-Range": "bytes 80-99/100", "Content-Length": "20"], 100, nil),
        (206, ["Content-Range": "bytes 80-99/100", "Content-Length": "20"], 20, .stop(.cantDownload)),
        (206, [:], 100, .stop(.cantDownload)),
    ]
    for (status, headers, bytes, expected) in cases {
        let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers))
        #expect(DownloadResponse.rejection(response: response, bytes: bytes) == expected, "HTTP \(status), \(headers), \(String(describing: bytes))")
    }
    #expect(DownloadResponse.rejection(response: nil) == .stop(.cantDownload))
}

@Test func spaceReservedIsTheAmountStillToArrive() {
    let cases: [(DownloadState, Int64, Int64, Int64)] = [
        (.queued, 100, 5, 95),
        (.downloading, 100, 60, 40),
        (.paused, 100, 80, 20),
        (.waiting(.space(needed: 5_000, free: 10)), 100, 75, 25),
        (.waiting(.wifi), 100, 90, 10),
        (.done, 100, 55, 0),
        (.stopped(.gone), 100, 25, 0),
        (.queued, 0, 25, 0),
        (.downloading, 100, 125, 0),
        (.queued, 10, -1, 10),
    ]
    let downloads = cases.enumerated().map { index, row in
        let (state, total, bytes, _) = row
        let manifest = DownloadManifest(itemID: String(index), serverID: "s", sourceID: "src", container: "mkv", total: total)
        return Download(manifest: manifest, bytes: bytes, state: state)
    }
    for (download, row) in zip(downloads, cases) {
        #expect(Download.reservedBytes([download]) == row.3, "\(download.state), \(download.bytes) of \(download.manifest.total)")
    }
    #expect(Download.reservedBytes(downloads) == 200)
    var huge = downloads[0]
    huge.manifest.total = Int64.max
    huge.bytes = 0
    #expect(Download.reservedBytes(downloads + [huge]) == Int64.max)
}

@Test func everyDownloadStateHasAClassification() {
    enum Category: Hashable { case waiting, outOfSpace, stopped, resumable, active, pausable, holdsSpace }
    let cases: [(DownloadState, Set<Category>)] = [
        (.queued, [.pausable, .holdsSpace]),
        (.downloading, [.active, .pausable, .holdsSpace]),
        (.startingOver, [.active, .pausable, .holdsSpace]),
        (.paused, [.resumable, .holdsSpace]),
        (.done, []),
        (.waiting(.unreachable), [.waiting, .pausable, .holdsSpace]),
        (.waiting(.wifi), [.waiting, .pausable, .holdsSpace]),
        (.waiting(.streaming), [.waiting, .pausable, .holdsSpace]),
        (.waiting(.space(needed: 50, free: 0)), [.waiting, .outOfSpace, .pausable, .holdsSpace]),
        (.stopped(.cantDownload), [.stopped, .resumable]),
        (.stopped(.signIn), [.stopped, .resumable]),
        (.stopped(.forbidden), [.stopped, .resumable]),
        (.stopped(.gone), [.stopped, .resumable]),
    ]
    for (state, categories) in cases {
        #expect(state.isWaiting == categories.contains(.waiting), "\(state)")
        #expect(state.isOutOfSpace == categories.contains(.outOfSpace), "\(state)")
        #expect(state.isStopped == categories.contains(.stopped), "\(state)")
        #expect(state.isResumable == categories.contains(.resumable), "\(state)")
        #expect(state.isActive == categories.contains(.active), "\(state)")
        #expect(state.isPausable == categories.contains(.pausable), "\(state)")
        #expect(state.holdsSpace == categories.contains(.holdsSpace), "\(state)")
    }
}
