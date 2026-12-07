//
//  BackgroundDownloadSession.swift
//  Bluefin
//
//  Created by Jacob Marcuson on 8/22/26.
//

import Foundation
#if os(iOS)
import UIKit
#endif

/// Minimal metadata needed to finish writing a `DownloadedTrack` row — round-tripped through
/// `URLSessionTask.taskDescription` (a plain string the OS persists with the task itself) so a
/// download can still be finalized correctly even if iOS fully terminated the app while it was in
/// flight and only relaunched it later to hand off the finished transfer, when nothing about the
/// original `BaseItemDto` survives in memory anymore.
nonisolated struct DownloadTaskPayload: Codable {
    let id: String
    let title: String
    let artistName: String
    let albumName: String
    let albumId: String?
    let durationTicks: Int64
    /// 1-based; optional so payloads persisted by older builds still decode.
    var attempt: Int?

    init(item: BaseItemDto) {
        id = item.Id
        title = item.Name
        artistName = item.AlbumArtist ?? item.Artists?.first ?? ""
        albumName = item.Album ?? ""
        albumId = item.AlbumId
        durationTicks = item.RunTimeTicks ?? 0
        attempt = 1
    }

    var jsonString: String? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decode(from jsonString: String?) -> DownloadTaskPayload? {
        guard let jsonString, let data = jsonString.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(DownloadTaskPayload.self, from: data)
    }
}

/// Runs downloads on a background `URLSession`, which the OS (`nsurlsessiond`) keeps transferring
/// independently of the app's process — while it's backgrounded, suspended, the screen is locked,
/// or after iOS has terminated it.
///
/// Only `maxInFlight` transfers are ever in the session at once; the rest wait in a persisted queue
/// (`DownloadQueue`). Each transcoded download makes the Jellyfin server run its own ffmpeg job, and
/// `httpMaximumConnectionsPerHost` doesn't bound that — over HTTP/2 every request shares one
/// connection — so handing a whole artist to the session at once started hundreds of transcodes and
/// stalled everything. The queue is refilled from the delegate callbacks, not from in-app tasks, so
/// it keeps advancing whenever iOS wakes the app to deliver finished transfers — including after a
/// termination. Retries go back on the front of the same queue.
///
/// Two completion paths exist because the app itself may or may not still be alive when a transfer
/// finishes: if it's still running, `download(remoteURL:payload:)`'s continuation resumes normally;
/// if not, the delegate finalizes the download itself from the task's `taskDescription`.
final class BackgroundDownloadSession: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let shared = BackgroundDownloadSession()

    /// Posted (on the main queue) when a download finished or failed with no in-app caller waiting
    /// for it — i.e. one that outlived the process that started it — so the UI can refresh.
    static let didChangeNotification = Notification.Name("BackgroundDownloadSession.didChange")

    private static let sessionIdentifier = "com.bluefin.downloads"
    private static let maxAttempts = 3
    /// Matches what the app ran before background downloads, which the server handled fine.
    private static let maxInFlight = 4

    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.allowsCellularAccess = true
        configuration.httpMaximumConnectionsPerHost = Self.maxInFlight
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    /// Used only while the app is in the background *and* held alive by a continued-processing task
    /// (`ContinuedDownloadTask`). Background-session transfers created while the app is in the
    /// background are discretionary — iOS held each refill for up to an hour — whereas an ordinary
    /// session in a running app starts immediately. Its transfers die with the process, so they're
    /// tracked in `DownloadQueue`'s in-process list and put back in the queue if the app goes away.
    private lazy var foregroundSession: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 120
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    private typealias Completion = CheckedContinuation<(fileURL: URL, response: HTTPURLResponse?), Error>

    private let lock = NSLock()
    /// Keyed by item ID rather than task ID — a retry replaces the task but keeps the same waiter.
    private var continuations: [String: Completion] = [:]
    /// Cold-path finalizations still writing to the store; the background completion handler waits
    /// for these so iOS doesn't suspend the app halfway through recording a finished download.
    private var pendingFinalizations: [Task<Void, Never>] = []
    /// Tasks this class cancelled only to move them back into the queue — their cancellation isn't
    /// a failure. Keyed per session, since task identifiers are only unique within one.
    private var requeuedTaskKeys: Set<String> = []
    private var isPumping = false
    private var needsPump = false
    /// Set while a `ContinuedDownloadTask` is keeping the app running.
    private var keepsAppAlive = false
    private var isAppInBackground = false
    private var appStateObservers: [NSObjectProtocol] = []

    /// Handed in by `AppDelegate` when iOS relaunches the app specifically to deliver background
    /// session events; called once every pending delegate callback has been replayed.
    var backgroundCompletionHandler: (() -> Void)?

    private override init() {
        super.init()
    }

    /// Reconnects to the background session at launch and resumes the queue. Also trims a session
    /// holding more than `maxInFlight` tasks (build 24 enqueued whole batches at once) back to the
    /// limit, moving the excess into the queue, and re-queues anything an in-process transfer was
    /// working on when the previous process ended.
    func activate() {
        DownloadQueue.restoreInProcess()
        observeAppState()
        session.getAllTasks { tasks in
            let active = tasks
                .filter { $0.state == .running || $0.state == .suspended }
                .sorted { $0.taskIdentifier < $1.taskIdentifier }
            self.requeue(Array(active.dropFirst(Self.maxInFlight)), in: self.session)
            Task { await self.pump() }
        }
    }

    private func observeAppState() {
        #if os(iOS)
        guard lock.withLock({ appStateObservers.isEmpty }) else { return }
        let center = NotificationCenter.default
        let background = center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { [weak self] _ in
            self?.lock.withLock { self?.isAppInBackground = true }
        }
        let foreground = center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { [weak self] _ in
            self?.lock.withLock { self?.isAppInBackground = false }
        }
        lock.withLock { appStateObservers = [background, foreground] }
        #endif
    }

    /// Called by `ContinuedDownloadTask` when it starts and when it ends (finished or expired).
    /// Once the app is no longer being held alive, in-process transfers would die at suspension, so
    /// they go back in the queue for the background session to take over.
    func setKeepsAppAlive(_ alive: Bool) {
        lock.withLock { keepsAppAlive = alive }
        if alive {
            Task { await pump() }
            return
        }
        foregroundSession.getAllTasks { tasks in
            self.requeue(tasks.filter { $0.state == .running || $0.state == .suspended }, in: self.foregroundSession)
            Task { await self.pump() }
        }
    }

    /// Cancels `tasks` without failing them and puts them back at the front of the queue.
    private func requeue(_ tasks: [URLSessionTask], in session: URLSession) {
        guard !tasks.isEmpty else { return }
        var entries: [DownloadQueue.Entry] = []
        for task in tasks {
            guard let url = task.originalRequest?.url,
                  let payload = DownloadTaskPayload.decode(from: task.taskDescription) else { continue }
            entries.append(.init(url: url, payload: payload))
        }
        lock.withLock { requeuedTaskKeys.formUnion(tasks.map { key(for: $0, in: session) }) }
        DownloadQueue.prepend(entries)
        tasks.forEach { $0.cancel() }
    }

    private func key(for task: URLSessionTask, in session: URLSession) -> String {
        "\(session === foregroundSession ? "fg" : "bg")-\(task.taskIdentifier)"
    }

    private func activeTasks() async -> [URLSessionTask] {
        let all = await session.allTasks + foregroundSession.allTasks
        return all.filter { $0.state == .running || $0.state == .suspended }
    }

    /// IDs of songs still waiting or transferring — including ones started by an earlier launch.
    func inFlightItemIds() async -> Set<String> {
        var ids = Set(await activeTasks().compactMap { DownloadTaskPayload.decode(from: $0.taskDescription)?.id })
        ids.formUnion(DownloadQueue.itemIds())
        return ids
    }

    /// Queues a background transfer, resuming once the file is safely relocated to a stable
    /// temporary location — the location the delegate hands back is deleted the instant its callback
    /// returns, so this hands back a copy the caller owns. Retries happen inside the session; this
    /// only throws once every attempt has failed or the download was cancelled.
    func download(remoteURL: URL, payload: DownloadTaskPayload) async throws -> (fileURL: URL, response: HTTPURLResponse?) {
        let itemId = payload.id
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                continuations[itemId] = continuation
                lock.unlock()
                DownloadQueue.append([.init(url: remoteURL, payload: payload)])
                Task { await self.pump() }
            }
        } onCancel: {
            self.cancel(itemId: itemId)
        }
    }

    /// Cancels a download whether it's still queued or already transferring.
    func cancel(itemId: String) {
        if DownloadQueue.remove(itemId: itemId) {
            takeContinuation(for: itemId)?.resume(throwing: CancellationError())
        }
        Task {
            for task in await activeTasks() where DownloadTaskPayload.decode(from: task.taskDescription)?.id == itemId {
                task.cancel()
            }
        }
    }

    /// Tops the session back up to `maxInFlight` transfers from the queue. Serialized: a pump that
    /// arrives while one is running just makes that one go around again.
    private func pump() async {
        let shouldRun = lock.withLock { () -> Bool in
            if isPumping {
                needsPump = true
                return false
            }
            isPumping = true
            return true
        }
        guard shouldRun else { return }

        while true {
            let active = await activeTasks().count
            let inProcess = lock.withLock { keepsAppAlive && isAppInBackground }
            for entry in DownloadQueue.popFirst(Self.maxInFlight - active) {
                let target = inProcess ? foregroundSession : session
                if inProcess { DownloadQueue.markInProcess(entry) }
                let task = target.downloadTask(with: entry.url)
                task.taskDescription = entry.payload.jsonString
                task.resume()
            }

            let goAgain = lock.withLock { () -> Bool in
                if needsPump {
                    needsPump = false
                    return true
                }
                isPumping = false
                return false
            }
            if !goAgain {
                await reportRemaining()
                return
            }
        }
    }

    /// Keeps the continued-processing task's progress current, and lets it finish once the queue
    /// is empty.
    private func reportRemaining() async {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            let remaining = await activeTasks().count + DownloadQueue.count()
            ContinuedDownloadTask.shared.update(remaining: remaining)
        }
        #endif
    }

    private func itemFinished() {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            ContinuedDownloadTask.shared.itemFinished()
        }
        #endif
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let response = downloadTask.response as? HTTPURLResponse
        guard let response, (200...299).contains(response.statusCode) else {
            retryOrFail(downloadTask, error: URLError(.badServerResponse))
            return
        }

        // Must relocate synchronously — the OS deletes `location` as soon as this method returns.
        let stableCopy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.moveItem(at: location, to: stableCopy)
        } catch {
            retryOrFail(downloadTask, error: error)
            return
        }

        let payload = DownloadTaskPayload.decode(from: downloadTask.taskDescription)
        itemFinished()
        if let payload, let continuation = takeContinuation(for: payload.id) {
            continuation.resume(returning: (stableCopy, response))
            return
        }

        // No continuation waiting means the app process that started this download is gone — finish
        // the job ourselves using only what's recoverable from the task itself.
        guard let payload else { return }
        track(Task {
            await DownloadStore.shared.finalizeColdDownload(payload: payload, tempFileURL: stableCopy, response: response)
            Self.postDidChange()
        })
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let taskKey = key(for: task, in: session)
        let wasRequeued = lock.withLock { requeuedTaskKeys.remove(taskKey) != nil }
        if session === foregroundSession, let id = DownloadTaskPayload.decode(from: task.taskDescription)?.id {
            DownloadQueue.clearInProcess(itemId: id)
        }
        if let error, !wasRequeued {
            retryOrFail(task, error: error)
        }
        // A slot just opened up.
        track(Task { await self.pump() })
    }

    /// Puts a failed transfer back at the front of the queue until it runs out of attempts, then
    /// reports the failure to whoever is waiting — if anyone.
    private func retryOrFail(_ task: URLSessionTask, error: Error) {
        guard let payload = DownloadTaskPayload.decode(from: task.taskDescription) else { return }
        let cancelled = (error as? URLError)?.code == .cancelled
        let attempt = payload.attempt ?? 1

        if !cancelled, attempt < Self.maxAttempts, let url = task.originalRequest?.url {
            var next = payload
            next.attempt = attempt + 1
            DownloadQueue.prepend([.init(url: url, payload: next)])
            return
        }

        if !cancelled { itemFinished() }
        if let continuation = takeContinuation(for: payload.id) {
            continuation.resume(throwing: error)
        } else {
            Self.postDidChange()
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task {
            // Drain everything the replayed callbacks started — including the pumps that hand the
            // session its next batch, which must happen before iOS suspends the app again.
            while true {
                let work = lock.withLock {
                    let work = pendingFinalizations
                    pendingFinalizations.removeAll()
                    return work
                }
                if work.isEmpty { break }
                for item in work { await item.value }
            }
            await self.pump()
            // A batch that finished entirely in the background still needs its album/artist/playlist
            // recorded, since the in-app code that would have done it may no longer exist.
            await PendingDownloadGroups.resolve(inFlightIds: await self.inFlightItemIds())
            await MainActor.run {
                self.backgroundCompletionHandler?()
                self.backgroundCompletionHandler = nil
            }
        }
    }

    private func track(_ task: Task<Void, Never>) {
        lock.lock()
        pendingFinalizations.append(task)
        lock.unlock()
    }

    private static func postDidChange() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: didChangeNotification, object: nil)
        }
    }

    private func takeContinuation(for itemId: String) -> Completion? {
        lock.lock()
        defer { lock.unlock() }
        return continuations.removeValue(forKey: itemId)
    }
}

/// Songs waiting for a slot in `BackgroundDownloadSession`, persisted so the queue survives the app
/// being terminated in the background and resumes on the next launch or wake.
nonisolated enum DownloadQueue {
    struct Entry: Codable {
        let url: URL
        let payload: DownloadTaskPayload
    }

    private static let defaultsKey = "com.bluefin.downloads.queue"
    private static let lock = NSLock()

    static func append(_ entries: [Entry]) {
        guard !entries.isEmpty else { return }
        update { queue in
            let ids = Set(entries.map(\.payload.id))
            queue.removeAll { ids.contains($0.payload.id) }
            queue.append(contentsOf: entries)
        }
    }

    static func prepend(_ entries: [Entry]) {
        guard !entries.isEmpty else { return }
        update { queue in
            let ids = Set(entries.map(\.payload.id))
            queue.removeAll { ids.contains($0.payload.id) }
            queue.insert(contentsOf: entries, at: 0)
        }
    }

    static func count() -> Int {
        lock.withLock { load().count }
    }

    // In-process transfers (see `BackgroundDownloadSession.foregroundSession`) don't survive the
    // process, so they're remembered here until they end and put back in the queue at next launch.
    private static let inProcessKey = "com.bluefin.downloads.inProcess"

    static func markInProcess(_ entry: Entry) {
        updateInProcess { $0.removeAll { $0.payload.id == entry.payload.id }; $0.append(entry) }
    }

    static func clearInProcess(itemId: String) {
        updateInProcess { $0.removeAll { $0.payload.id == itemId } }
    }

    static func restoreInProcess() {
        var orphans: [Entry] = []
        updateInProcess { entries in
            orphans = entries
            entries.removeAll()
        }
        prepend(orphans)
    }

    private static func updateInProcess(_ change: (inout [Entry]) -> Void) {
        lock.withLock {
            var entries: [Entry] = []
            if let data = UserDefaults.standard.data(forKey: inProcessKey) {
                entries = (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
            }
            change(&entries)
            UserDefaults.standard.set(try? JSONEncoder().encode(entries), forKey: inProcessKey)
        }
    }

    static func popFirst(_ count: Int) -> [Entry] {
        guard count > 0 else { return [] }
        var popped: [Entry] = []
        update { queue in
            popped = Array(queue.prefix(count))
            queue.removeFirst(popped.count)
        }
        return popped
    }

    @discardableResult
    static func remove(itemId: String) -> Bool {
        var removed = false
        update { queue in
            let before = queue.count
            queue.removeAll { $0.payload.id == itemId }
            removed = queue.count != before
        }
        return removed
    }

    static func itemIds() -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return Set(load().map(\.payload.id))
    }

    private static func load() -> [Entry] {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    private static func update(_ change: (inout [Entry]) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        var queue = load()
        change(&queue)
        UserDefaults.standard.set(try? JSONEncoder().encode(queue), forKey: defaultsKey)
    }
}

/// Album/artist/playlist downloads that were started but not yet recorded as a `DownloadedGroup`.
/// Persisted so a batch that finishes after the app was terminated still shows up as one group in
/// Downloads — resolved when the background session reports it's done, and at every launch.
nonisolated enum PendingDownloadGroups {
    struct Entry: Codable {
        let id: String
        let kind: String
        let name: String
        let songIds: [String]
    }

    private static let defaultsKey = "com.bluefin.downloads.pendingGroups"
    private static let lock = NSLock()

    static func add(_ entry: Entry) {
        update { entries in
            entries.removeAll { $0.id == entry.id }
            entries.append(entry)
        }
    }

    static func remove(id: String) {
        update { entries in entries.removeAll { $0.id == id } }
    }

    /// Records every pending group none of whose songs are still transferring, using whichever of
    /// its songs actually downloaded, and forgets it.
    static func resolve(inFlightIds: Set<String>) async {
        let ready = load().filter { entry in entry.songIds.allSatisfy { !inFlightIds.contains($0) } }
        guard !ready.isEmpty else { return }
        let downloaded = await DownloadStore.shared.downloadedTrackIds()
        for entry in ready {
            let succeeded = entry.songIds.filter { downloaded.contains($0) }
            if !succeeded.isEmpty {
                await DownloadStore.shared.recordGroup(id: entry.id, kind: entry.kind, name: entry.name, songIds: succeeded)
            }
            remove(id: entry.id)
        }
    }

    private static func load() -> [Entry] {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    private static func update(_ change: (inout [Entry]) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        var entries = load()
        change(&entries)
        UserDefaults.standard.set(try? JSONEncoder().encode(entries), forKey: defaultsKey)
    }
}
