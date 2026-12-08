//
//  DownloadManager.swift
//  Bluefin
//
//  Created by Jacob Marcuson on 8/22/26.
//

import Combine
import Foundation

/// The state a song/album/artist/playlist's download button should show.
enum DownloadState {
    case notDownloaded
    case downloading
    case downloaded
}

enum DownloadedGroupKind: String {
    case artist
    case album
    case playlist
}

/// Identifies the artist/album/playlist a batch download belongs to, so it can be recorded as a
/// single group (see `DownloadedGroup`) instead of just a pile of individually-downloaded songs.
struct DownloadGroupInfo {
    let id: String
    let kind: DownloadedGroupKind
    let name: String
}

/// A downloaded artist/album/playlist, as shown in the Library "Downloads" section.
struct DownloadedGroupSummary: Identifiable {
    let id: String
    let kind: DownloadedGroupKind
    let name: String
    let songIds: Set<String>
}

/// UI-facing coordinator for explicit downloads — orchestrates `DownloadStore.download(item:)` per
/// song and publishes per-item state so every song row, context menu, and container "..." menu
/// across the app can reflect it reactively without each polling the (actor-isolated) store itself.
@MainActor
final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()

    @Published private(set) var downloadedItemIds: Set<String> = []
    @Published private(set) var downloadingItemIds: Set<String> = []
    @Published private(set) var downloadedGroups: [DownloadedGroupSummary] = []

    private var downloadTasks: [String: Task<Void, Never>] = [:]
    /// Songs the background session is still transferring for an earlier launch of the app — no
    /// in-app task is waiting on them, so they're tracked separately and refreshed as they land.
    private var restoredItemIds: Set<String> = []
    private var observer: NSObjectProtocol?

    private init() {
        observer = NotificationCenter.default.addObserver(
            forName: BackgroundDownloadSession.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.syncWithBackgroundSession() }
            }
        }
        Task { await syncWithBackgroundSession() }
    }

    /// Picks up whatever happened while the app wasn't running: downloads that finished, ones still
    /// in flight from a previous launch, and album/artist/playlist batches now complete.
    private func syncWithBackgroundSession() async {
        let inFlight = await BackgroundDownloadSession.shared.inFlightItemIds()
        let orphaned = inFlight.subtracting(downloadTasks.keys)
        downloadingItemIds.subtract(restoredItemIds.subtracting(orphaned))
        restoredItemIds = orphaned
        downloadingItemIds.formUnion(orphaned)
        await PendingDownloadGroups.resolve(inFlightIds: inFlight)
        await refreshDownloadedIds()
        await refreshDownloadedGroups()
    }

    func state(for itemId: String) -> DownloadState {
        if downloadingItemIds.contains(itemId) { return .downloading }
        if downloadedItemIds.contains(itemId) { return .downloaded }
        return .notDownloaded
    }

    /// The combined state of a whole container (album/artist/playlist): downloading if any of its
    /// songs are, downloaded only once every song is, otherwise not-downloaded.
    func state(for songs: [BaseItemDto]) -> DownloadState {
        guard !songs.isEmpty else { return .notDownloaded }
        if songs.contains(where: { downloadingItemIds.contains($0.Id) }) { return .downloading }
        if songs.allSatisfy({ downloadedItemIds.contains($0.Id) }) { return .downloaded }
        return .notDownloaded
    }

    func download(_ song: BaseItemDto) {
        let task = startDownloadTask(for: song)
        Task {
            await task.value
            if !downloadedItemIds.contains(song.Id) {
                ToastCenter.shared.show("Couldn't download \(song.Name)", isError: true)
            }
        }
    }

    /// Downloading a whole album/artist/playlist also records it as a group once every song in it
    /// has actually finished downloading, so the Library "Downloads" section shows just that one
    /// artist/album/playlist rather than every song inside it individually.
    func download(_ songs: [BaseItemDto], group: DownloadGroupInfo? = nil) {
        // Persisted first, so the group is still recorded if iOS terminates the app before the
        // batch finishes (see `PendingDownloadGroups`).
        if let group {
            PendingDownloadGroups.add(.init(id: group.id, kind: group.kind.rawValue, name: group.name, songIds: songs.map(\.Id)))
        }
        Task {
            // Every song is handed to the background session at once — it limits concurrency
            // itself, and keeps working through the queue while the app is suspended.
            let tasks = songs.map { startDownloadTask(for: $0) }
            for task in tasks { await task.value }
            guard let group else { return }
            PendingDownloadGroups.remove(id: group.id)

            let succeededIds = songs.map(\.Id).filter { downloadedItemIds.contains($0) }
            guard !succeededIds.isEmpty else {
                ToastCenter.shared.show("Couldn't download \(group.name)", isError: true)
                return
            }
            await DownloadStore.shared.recordGroup(id: group.id, kind: group.kind.rawValue, name: group.name, songIds: succeededIds)
            await refreshDownloadedGroups()
            if succeededIds.count < songs.count {
                ToastCenter.shared.show("Downloaded \(succeededIds.count) of \(songs.count) songs from \(group.name)", isError: true)
            } else {
                ToastCenter.shared.show("Downloaded \(group.name)")
            }
        }
    }

    /// Downloads several artists/albums/playlists at once (Quick Download), recording each as its
    /// own group, with one summary toast at the end instead of one per group.
    func download(batch: [(songs: [BaseItemDto], group: DownloadGroupInfo)]) {
        let batch = batch.filter { !$0.songs.isEmpty }
        guard !batch.isEmpty else { return }
        for entry in batch {
            PendingDownloadGroups.add(.init(
                id: entry.group.id, kind: entry.group.kind.rawValue, name: entry.group.name, songIds: entry.songs.map(\.Id)
            ))
        }
        Task {
            // Started all at once: `BackgroundDownloadSession` queues them and runs a few at a time.
            let tasks = batch.map { entry in entry.songs.map { startDownloadTask(for: $0) } }
            var incomplete = 0
            for (entry, groupTasks) in zip(batch, tasks) {
                for task in groupTasks { await task.value }
                PendingDownloadGroups.remove(id: entry.group.id)
                let succeededIds = entry.songs.map(\.Id).filter { downloadedItemIds.contains($0) }
                if succeededIds.count < entry.songs.count { incomplete += 1 }
                guard !succeededIds.isEmpty else { continue }
                await DownloadStore.shared.recordGroup(
                    id: entry.group.id, kind: entry.group.kind.rawValue, name: entry.group.name, songIds: succeededIds
                )
            }
            await refreshDownloadedGroups()
            let noun = batch.count == 1 ? batch[0].group.name : "\(batch.count) items"
            if incomplete > 0 {
                ToastCenter.shared.show("Some songs in \(incomplete) of \(batch.count) items couldn't be downloaded", isError: true)
            } else {
                ToastCenter.shared.show("Downloaded \(noun)")
            }
        }
    }

    func cancelDownload(_ song: BaseItemDto) {
        if restoredItemIds.remove(song.Id) != nil {
            BackgroundDownloadSession.shared.cancel(itemId: song.Id)
        }
        downloadTasks[song.Id]?.cancel()
        downloadTasks[song.Id] = nil
        downloadingItemIds.remove(song.Id)
    }

    func cancelDownload(_ songs: [BaseItemDto]) {
        for song in songs {
            cancelDownload(song)
        }
    }

    func removeDownload(_ song: BaseItemDto) {
        downloadedItemIds.remove(song.Id)
        Task {
            await DownloadStore.shared.remove(itemId: song.Id)
            await refreshDownloadedGroups()
        }
    }

    /// Removing a whole album/artist/playlist's download also drops its group record.
    func removeDownload(_ songs: [BaseItemDto], group: DownloadGroupInfo? = nil) {
        for song in songs {
            downloadedItemIds.remove(song.Id)
        }
        Task {
            for song in songs {
                await DownloadStore.shared.remove(itemId: song.Id)
            }
            if let group {
                await DownloadStore.shared.removeGroup(id: group.id)
            }
            await refreshDownloadedGroups()
        }
    }

    func refreshDownloadedIds() async {
        downloadedItemIds = await DownloadStore.shared.downloadedTrackIds()
    }

    /// Called after a full library sync — drops any download whose underlying item is no longer on
    /// the server, so a deleted artist/album/playlist/song doesn't leave an offline copy behind with
    /// no way to notice or remove it.
    @discardableResult
    func pruneDeletedDownloads(
        validSongIds: Set<String>, validArtistIds: Set<String>, validAlbumIds: Set<String>, validPlaylistIds: Set<String>
    ) async -> Int {
        let removedCount = await DownloadStore.shared.pruneDeleted(
            validSongIds: validSongIds, validArtistIds: validArtistIds, validAlbumIds: validAlbumIds, validPlaylistIds: validPlaylistIds
        )
        guard removedCount > 0 else { return 0 }
        await refreshDownloadedIds()
        await refreshDownloadedGroups()
        return removedCount
    }

    func refreshDownloadedGroups() async {
        let groups = await DownloadStore.shared.downloadedGroups()
        downloadedGroups = groups.compactMap { info in
            guard let kind = DownloadedGroupKind(rawValue: info.kind) else { return nil }
            return DownloadedGroupSummary(id: info.id, kind: kind, name: info.name, songIds: Set(info.songIds))
        }
    }

    @discardableResult
    private func startDownloadTask(for song: BaseItemDto) -> Task<Void, Never> {
        if let existing = downloadTasks[song.Id] { return existing }
        guard !downloadedItemIds.contains(song.Id), !restoredItemIds.contains(song.Id) else { return Task {} }

        downloadingItemIds.insert(song.Id)
        let task = Task { [weak self] in
            let succeeded = await DownloadStore.shared.download(item: song)
            guard let self else { return }
            self.downloadTasks[song.Id] = nil
            self.downloadingItemIds.remove(song.Id)
            if succeeded {
                self.downloadedItemIds.insert(song.Id)
            }
        }
        downloadTasks[song.Id] = task
        return task
    }
}
