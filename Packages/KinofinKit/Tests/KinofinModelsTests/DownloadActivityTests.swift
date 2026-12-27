import KinofinKit
import KinofinModels
import Testing

@Suite struct DownloadActivityTests {
    @Test func submissionRequiresNewWorkFromThePerson() {
        let running = row("Film", .downloading)
        let queued = row("Next", .queued)
        let waiting = row("Other", .waiting(.wifi), server: "other")
        let downloads = [running, queued, waiting]
        func submits(_ ids: Set<String>, hasTask: Bool = false) -> Bool {
            DownloadActivity.shouldSubmit(userStarted: ids, downloads: downloads, restarting: [], hasTask: hasTask)
        }
        #expect(submits([running.id]))
        #expect(submits([queued.id]))
        #expect(!submits([]))
        #expect(!submits([running.id], hasTask: true))
        #expect(!submits([waiting.id]))
        #expect(
            !DownloadActivity.shouldSubmit(
                userStarted: [queued.id], downloads: [queued], restarting: [], hasTask: false))
        #expect(
            DownloadActivity.shouldSubmit(
                userStarted: [queued.id], downloads: [queued], restarting: [queued.id], hasTask: false))
    }

    @Test func progressWeightsBytesAndKeepsCompletedTitlesInTheActivity() {
        var activity = DownloadActivity()
        var movie = row("Film", .downloading, bytes: 20, total: 100)
        var next = row("Next", .queued, total: 300)
        let other = row("Other", .downloading, server: "other", bytes: 40, total: 100)
        let old = row("Old", .done, bytes: 900, total: 900)
        let first = activity.update([movie, old], restarting: []) { $0.manifest.itemID }
        #expect(first.title == "Film")
        #expect(first.fraction == 0.2)

        let combined = activity.update([movie, next, other, old], restarting: []) { $0.manifest.itemID }
        #expect(combined.title == "Film and 2 More")
        #expect(combined.fraction == 0.12)
        #expect(combined.completion == nil)

        movie.state = .done
        movie.bytes = 100
        next.state = .downloading
        next.bytes = 10
        var finished = other
        finished.state = .done
        finished.bytes = 100
        let last = activity.update([movie, next, finished, old], restarting: []) { $0.manifest.itemID }
        #expect(last.title == "Next")
        #expect(last.fraction == 0.42)
        #expect(last.pausableIDs == [next.id])
        next.state = .done
        let done = activity.update([movie, next, finished, old], restarting: []) { $0.manifest.itemID }
        #expect(done.completion == true && done.title == "Film and 2 More" && done.subtitle == "Ready to watch offline")
    }

    /// The two lines name what's coming in and say how far it got, never just a count.
    @Test func namesTheTitlesAndSaysHowFarAndHowLong() {
        var activity = DownloadActivity()
        var film = row("UNABOMBER", .downloading, total: 9_000_000_000)
        let next = row("Valkyrie", .queued, total: 8_000_000_000)
        let start = activity.update([next, film], restarting: []) { $0.manifest.itemID }
        #expect(start.title == "UNABOMBER and Valkyrie" && start.subtitle == "17 GB")
        film.bytes = 3_200_000_000
        let moving = activity.update([next, film], restarting: [], rates: [film.id: 23_000_000]) { $0.manifest.itemID }
        #expect(moving.title == "UNABOMBER and Valkyrie" && moving.subtitle == "3.2 of 17.0 GB, 10 min left")
    }

    @Test func seasonBatchUsesItsShowNameAndHandlesUnknownSizes() {
        var activity = DownloadActivity()
        let batch = DownloadManifest.NotificationBatch(title: "Harbour Lights", seasons: [1, 2], episodeCount: 2)
        var first = row("Episode 1", .downloading, bytes: 30, total: 0)
        var second = row("Episode 2", .queued, total: 0)
        first.manifest.notificationBatch = batch
        second.manifest.notificationBatch = batch
        let unknown = activity.update([first, second], restarting: []) { _ in nil }
        #expect(unknown.title == "Harbour Lights" && unknown.subtitle == "Starting…")
        #expect(unknown.fraction == 0)

        first.manifest.total = 10
        #expect(activity.update([first, second], restarting: []) { _ in nil }.fraction == 1)
    }

    @Test func absurdSizesFromAServerDontOverflow() {
        var activity = DownloadActivity()
        let rows = [row("A", .downloading, bytes: .min, total: .max), row("B", .downloading, bytes: .max, total: .max)]
        let update = activity.update(rows, restarting: [], rates: [rows[0].id: 1]) { $0.manifest.itemID }
        #expect(update.title == "A and B" && (0...1).contains(update.fraction))
    }

    @Test(arguments: [
        DownloadState.paused, .waiting(.wifi), .waiting(.unreachable), .waiting(.space(needed: 300, free: 200)),
    ])
    func blockedTransfersEndSuccessfully(_ blocked: DownloadState) {
        var activity = DownloadActivity()
        var movie = row("Film", .downloading)
        let queued = row("Next", .queued)
        #expect(activity.update([movie, queued], restarting: []) { _ in nil }.completion == nil)
        movie.state = blocked
        #expect(activity.update([movie, queued], restarting: []) { _ in nil }.completion == true)
    }

    @Test func completionFailsOnlyWhenEveryParticipantFails() {
        var activity = DownloadActivity()
        var movie = row("Film", .downloading)
        var next = row("Next", .queued)
        let oldFailure = row("Old", .stopped(.gone))
        _ = activity.update([movie, next, oldFailure], restarting: []) { _ in nil }
        movie.state = .stopped(.gone)
        next.state = .startingOver
        #expect(activity.update([movie, next, oldFailure], restarting: []) { _ in nil }.completion == nil)
        next.state = .stopped(.cantDownload)
        #expect(activity.update([movie, next, oldFailure], restarting: []) { _ in nil }.completion == false)
        next.state = .done
        #expect(activity.update([movie, next, oldFailure], restarting: []) { _ in nil }.completion == true)
    }

    private func row(
        _ id: String, _ state: DownloadState, server: String = "server", bytes: Int64 = 0, total: Int64 = 100
    ) -> Download {
        Download(
            manifest: DownloadManifest(itemID: id, serverID: server, sourceID: id, container: "mp4", total: total),
            bytes: bytes, state: state)
    }
}
