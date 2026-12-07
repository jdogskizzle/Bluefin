//
//  ContinuedDownloadTask.swift
//  Bluefin
//

#if os(iOS)
import BackgroundTasks
import Foundation

/// Keeps the app running in the background while a user-started batch of downloads finishes, via
/// iOS 26's continued-processing tasks (the system shows its progress as a Live Activity).
///
/// Without this, the background session can only be refilled when iOS wakes the app after the
/// current transfers finish, and any transfer created from the background is discretionary — iOS
/// was holding each next batch for an hour or more. While this task runs, the app is alive, so
/// `BackgroundDownloadSession` starts the next song the moment one finishes. If iOS expires the
/// task, the remaining queue falls back to the background session.
@available(iOS 26.0, *)
nonisolated final class ContinuedDownloadTask: @unchecked Sendable {
    static let shared = ContinuedDownloadTask()

    private let lock = NSLock()
    private var task: BGContinuedProcessingTask?
    private var isSubmitted = false
    private var finished: Int64 = 0

    /// Must match `BGTaskSchedulerPermittedIdentifiers` in Info.plist (`$(PRODUCT_BUNDLE_IDENTIFIER).downloads.*`).
    private static var identifierPrefix: String {
        (Bundle.main.bundleIdentifier ?? "com.bluefin") + ".downloads."
    }

    private init() {}

    /// Requests the task. Must be called while the app is in the foreground, in response to the
    /// user starting downloads. Does nothing if one is already requested or running.
    func begin() {
        let shouldSubmit = lock.withLock { () -> Bool in
            guard !isSubmitted else { return false }
            isSubmitted = true
            finished = 0
            return true
        }
        guard shouldSubmit else { return }

        let identifier = Self.identifierPrefix + UUID().uuidString
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { [weak self] task in
            guard let self, let task = task as? BGContinuedProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            self.run(task)
        }
        guard registered else {
            lock.withLock { isSubmitted = false }
            return
        }

        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: "Downloading Music", subtitle: "Starting…")
        request.strategy = .queue
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            lock.withLock { isSubmitted = false }
        }
    }

    private func run(_ task: BGContinuedProcessingTask) {
        task.expirationHandler = { [weak self] in
            self?.end(success: false)
        }
        lock.withLock { self.task = task }
        BackgroundDownloadSession.shared.setKeepsAppAlive(true)
    }

    func itemFinished() {
        lock.withLock { finished += 1 }
    }

    /// Updates the Live Activity, and completes the task once nothing is left to download.
    func update(remaining: Int) {
        let (task, done, total) = lock.withLock { () -> (BGContinuedProcessingTask?, Int64, Int64) in
            (self.task, finished, finished + Int64(remaining))
        }
        guard let task else { return }
        task.progress.totalUnitCount = max(total, 1)
        task.progress.completedUnitCount = done
        task.updateTitle("Downloading Music", subtitle: "\(done) of \(total) songs")
        if remaining == 0 {
            end(success: true)
        }
    }

    private func end(success: Bool) {
        let task = lock.withLock { () -> BGContinuedProcessingTask? in
            let task = self.task
            self.task = nil
            isSubmitted = false
            return task
        }
        guard let task else { return }
        task.setTaskCompleted(success: success)
        BackgroundDownloadSession.shared.setKeepsAppAlive(false)
    }
}
#endif
