#if os(iOS)
    import BackgroundTasks
    import Foundation
    import KinofinKit
    import KinofinModels
    import Network
    import Observation
    import UIKit

    @MainActor final class TouchDownloadActivity {
        private let identifier = Bundle.main.bundleIdentifier.map { $0 + ".downloads" }
        private let downloads = TouchDownloads.shared
        private let wifiPath = NWPathMonitor(prohibitedInterfaceTypes: [.cellular])
        /// With a VPN on, the one above says nothing of Wi-Fi coming and going under it.
        private let path = NWPathMonitor()
        /// What `wifiPath` last said; nil until it has.
        private var wifi: Bool?
        private var activity: DownloadActivity?
        private var task: BGContinuedProcessingTask?
        private var expiring = false
        /// Keeps the app running for a while once it is left, some 26 seconds, for what it carries itself.
        private var hold = UIBackgroundTaskIdentifier.invalid

        func register() {
            wifiPath.pathUpdateHandler = { [weak self] path in
                let available = path.status == .satisfied && !path.isExpensive && !path.isConstrained
                Task { @MainActor in self?.report(wifi: available) }
            }
            path.pathUpdateHandler = { [weak self] _ in Task { @MainActor in self?.report(wifi: self?.wifi) } }
            wifiPath.start(queue: .main)
            path.start(queue: .main)

            // As the app is left, not once it is in the background: what starts there, iOS puts off.
            let center = NotificationCenter.default
            center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.left() }
            }
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.returned() }
            }
            center.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.closes() }
            }

            guard let identifier else { return }
            let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) {
                [weak self] task in
                guard let task = task as? BGContinuedProcessingTask, let self else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.launch(task)
            }
            guard registered else { return }
            downloads.onUserDownloadStart = { [weak self] ids in self?.submit(ids, isAskedFor: true) }
            downloads.onCarry = { [weak self] ids in self?.submit(ids, isAskedFor: false) }
        }

        private func report(wifi available: Bool?) {
            guard let available else { return }
            wifi = available
            downloads.networkChanged(wifi: available)
        }

        private func left() {
            downloads.inFront = false
            if downloads.isCarrying { keepRunning() } else if task == nil { downloads.putDown() }
        }

        /// With the Live Activity too: nobody has seen yet whether that alone keeps the app running.
        private func keepRunning() {
            guard hold == .invalid else { return }
            hold = UIApplication.shared.beginBackgroundTask(withName: "Downloads") { [weak self] in self?.holdEnds() }
            if hold == .invalid { holdEnds() }
        }

        private func holdEnds() {
            let ended = hold
            hold = .invalid
            func end() { if ended != .invalid { UIApplication.shared.endBackgroundTask(ended) } }
            // The Live Activity may have begun meanwhile.
            if task != nil { downloads.keepParts { end() } } else { downloads.putDown { end() } }
        }

        private func returned() {
            downloads.inFront = true
            guard hold != .invalid else { return }
            UIApplication.shared.endBackgroundTask(hold)
            hold = .invalid
        }

        /// Swiped away, or closed by iOS while it runs: iOS doesn't wait for what the app leaves undone here. Saving
        /// took 6 milliseconds (the simulator).
        private func closes() {
            var isSaved = false
            downloads.putDown { isSaved = true }
            let end = Date.now + 2
            while !isSaved, .now < end { RunLoop.main.run(mode: .default, before: .now + 0.02) }
        }

        /// `isAskedFor`: by a tap just now, and not by the app for what it carries itself.
        private func submit(_ ids: Set<String>, isAskedFor: Bool) {
            let visible = downloads.visible
            let restarting = downloads.downloadTaskIDs
            guard let identifier,
                DownloadActivity.shouldSubmit(
                    userStarted: ids, downloads: visible,
                    restarting: restarting, hasTask: activity != nil)
            else {
                if isAskedFor { activity?.includeUserStarts(ids) }
                return
            }
            var activity = DownloadActivity(isAskedFor: isAskedFor)
            if isAskedFor { activity.includeUserStarts(ids) }
            let update = activity.update(visible, restarting: restarting, rates: downloads.rates, title: name)
            let request = BGContinuedProcessingTaskRequest(
                identifier: identifier, title: update.title, subtitle: update.subtitle)
            // The background session keeps transferring if iOS can't show the activity immediately. Nothing does that
            // for what the app carries itself, so that waits for its turn.
            request.strategy = downloads.isCarrying ? .queue : .fail
            do {
                self.activity = activity
                try BGTaskScheduler.shared.submit(request)
            } catch {
                self.activity = nil
            }
        }

        private func launch(_ task: BGContinuedProcessingTask) {
            let id = ObjectIdentifier(task)
            task.expirationHandler = { @Sendable [weak self] in
                Task { @MainActor in self?.expire(id) }
            }
            guard activity != nil, self.task == nil else {
                task.setTaskCompleted(success: false)
                return
            }
            self.task = task
            task.progress.totalUnitCount = 10_000
            // It can have waited until the app was left, and what the app carries was put down.
            if !downloads.inFront {
                downloads.carryOn()
                keepRunning()
            }
            observe(id)
        }

        private func observe(_ id: ObjectIdentifier) {
            guard let task, ObjectIdentifier(task) == id, !expiring else { return }
            let visible = withObservationTracking {
                downloads.visible
            } onChange: { [weak self] in
                // Read after TouchDownloads has finished processing the event, including starting the next queued file.
                Task { @MainActor in self?.observe(id) }
            }
            guard let update = update(for: visible) else { return }
            if task.title != update.title || task.subtitle != update.subtitle {
                task.updateTitle(update.title, subtitle: update.subtitle)
            }
            if let success = update.completion {
                finish(success)
            } else {
                let units = Int64(update.fraction * Double(task.progress.totalUnitCount))
                if task.progress.completedUnitCount != units { task.progress.completedUnitCount = units }
            }
        }

        private func expire(_ id: ObjectIdentifier) {
            guard let task, ObjectIdentifier(task) == id, !expiring, let update = update(for: downloads.visible) else {
                return
            }
            // Cancel and expiration share this callback, and iOS also ends an activity that stalls, as out of Wi-Fi's
            // reach. Nobody asked for a pause then, nor in one that the app began: the transfers stay with the system,
            // and only the activity ends. What the app carries is put down, and goes on once that is in front.
            guard downloads.isMoving(), !update.pausableIDs.isEmpty else { return finish(true) }
            expiring = true
            // Let URLSession save its resume data before completing the task.
            downloads.pause(update.pausableIDs) { [weak self] in self?.finish(false) }
        }

        private func update(for visible: [Download]) -> DownloadActivity.Update? {
            activity?.update(visible, restarting: downloads.downloadTaskIDs, rates: downloads.rates, title: name)
        }

        private func name(_ download: Download) -> String? { downloads.item(download).map(DownloadNotice.name) }

        private func finish(_ success: Bool) {
            let ended = task
            ended?.expirationHandler = nil
            task = nil
            activity = nil
            expiring = false
            func end() { ended?.setTaskCompleted(success: success) }
            // With the app left, nothing else may keep it running.
            if downloads.inFront { end() } else { downloads.putDown { end() } }
        }
    }
#endif
