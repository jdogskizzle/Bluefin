//
//  BackgroundDownloadSession.swift
//  Bluefin
//
//  Created by Jacob Marcuson on 8/22/26.
//

import Foundation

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
/// Everything that has to happen for a batch to finish lives *in the session*, not in app code:
/// - Every song in a batch is handed to the session up front; the session itself limits how many
///   run at once (`httpMaximumConnectionsPerHost`). Throttling in-app (start 4, await, start 4…)
///   stalled the moment the app was suspended, so only the first few songs ever downloaded unless
///   the app stayed open.
/// - Retries are re-enqueued from the delegate callback itself, with the attempt count carried in
///   the task's payload, so a failure while the app is suspended still gets retried.
///
/// Two completion paths exist because the app itself may or may not still be alive when a transfer
/// finishes: if it's still running, `download(remoteURL:payload:)`'s continuation resumes normally;
/// if iOS terminated the app and only relaunched it to deliver the finished transfer (see
/// `AppDelegate.application(_:handleEventsForBackgroundURLSession:completionHandler:)`), there's no
/// continuation waiting, so the delegate callback finalizes the download itself instead, using the
/// task's own `taskDescription` (see `DownloadTaskPayload`) to know what it was for.
final class BackgroundDownloadSession: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let shared = BackgroundDownloadSession()

    /// Posted (on the main queue) when a download finished or failed with no in-app caller waiting
    /// for it — i.e. one that outlived the process that started it — so the UI can refresh.
    static let didChangeNotification = Notification.Name("BackgroundDownloadSession.didChange")

    private static let sessionIdentifier = "com.bluefin.downloads"
    private static let maxAttempts = 3

    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.allowsCellularAccess = true
        configuration.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    private typealias Completion = CheckedContinuation<(fileURL: URL, response: HTTPURLResponse?), Error>

    private let lock = NSLock()
    /// Keyed by item ID rather than task ID — a retry replaces the task but keeps the same waiter.
    private var continuations: [String: Completion] = [:]
    /// Cold-path finalizations still writing to the store; the background completion handler waits
    /// for these so iOS doesn't suspend the app halfway through recording a finished download.
    private var pendingFinalizations: [Task<Void, Never>] = []

    /// Handed in by `AppDelegate` when iOS relaunches the app specifically to deliver background
    /// session events; called once every pending delegate callback has been replayed.
    var backgroundCompletionHandler: (() -> Void)?

    private override init() {
        super.init()
    }

    /// Ensures the background session exists — called once at launch so a relaunch-to-deliver-events
    /// reconnects to the same session immediately rather than waiting for the first download request.
    func activate() {
        _ = session
    }

    /// IDs of songs the session is still transferring — including ones started by an earlier launch.
    func inFlightItemIds() async -> Set<String> {
        let tasks = await session.allTasks
        return Set(tasks.compactMap { task in
            guard task.state == .running || task.state == .suspended else { return nil }
            return DownloadTaskPayload.decode(from: task.taskDescription)?.id
        })
    }

    /// Starts a background transfer, resuming once the file is safely relocated to a stable
    /// temporary location — the location the delegate hands back is deleted the instant its callback
    /// returns, so this hands back a copy the caller owns. Retries happen inside the session; this
    /// only throws once every attempt has failed or the download was cancelled.
    ///
    /// Wrapped in `withTaskCancellationHandler` deliberately: unlike `URLSession.shared`'s async
    /// convenience methods, a manually-created `URLSessionDownloadTask` doesn't stop on its own when
    /// the enclosing Swift `Task` is cancelled (e.g. via "Cancel Download") — this is what actually
    /// cancels the underlying transfer (whichever retry it's on), surfacing as a thrown error.
    func download(remoteURL: URL, payload: DownloadTaskPayload) async throws -> (fileURL: URL, response: HTTPURLResponse?) {
        let itemId = payload.id
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                continuations[itemId] = continuation
                lock.unlock()
                enqueue(url: remoteURL, payload: payload)
            }
        } onCancel: {
            self.cancelTasks(forItemId: itemId)
        }
    }

    private func enqueue(url: URL, payload: DownloadTaskPayload) {
        let task = session.downloadTask(with: url)
        task.taskDescription = payload.jsonString
        task.resume()
    }

    func cancel(itemId: String) { cancelTasks(forItemId: itemId) }

    private func cancelTasks(forItemId itemId: String) {
        session.getAllTasks { tasks in
            for task in tasks where DownloadTaskPayload.decode(from: task.taskDescription)?.id == itemId {
                task.cancel()
            }
        }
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
        guard let error else { return }
        retryOrFail(task, error: error)
    }

    /// Re-enqueues a failed transfer (from inside the delegate, so it works with the app suspended)
    /// until it runs out of attempts, then reports the failure to whoever is waiting — if anyone.
    private func retryOrFail(_ task: URLSessionTask, error: Error) {
        guard let payload = DownloadTaskPayload.decode(from: task.taskDescription) else { return }
        let cancelled = (error as? URLError)?.code == .cancelled
        let attempt = payload.attempt ?? 1

        if !cancelled, attempt < Self.maxAttempts, let url = task.originalRequest?.url {
            var next = payload
            next.attempt = attempt + 1
            enqueue(url: url, payload: next)
            return
        }

        if let continuation = takeContinuation(for: payload.id) {
            continuation.resume(throwing: error)
        } else {
            Self.postDidChange()
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        lock.lock()
        let finalizations = pendingFinalizations
        pendingFinalizations.removeAll()
        lock.unlock()

        Task {
            for finalization in finalizations { await finalization.value }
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
