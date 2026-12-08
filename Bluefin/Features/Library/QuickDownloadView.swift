//
//  QuickDownloadView.swift
//  Bluefin
//

import SwiftUI

/// Pick several artists, albums, or playlists and download them all in one go. One kind is shown
/// at a time (switch with the segmented control); selections are kept across switches, so a batch
/// can mix all three.
struct QuickDownloadView: View {
    enum Kind: String, CaseIterable, Identifiable {
        case artists = "Artists"
        case albums = "Albums"
        case playlists = "Playlists"
        var id: Self { self }

        var groupKind: DownloadedGroupKind {
            switch self {
            case .artists: .artist
            case .albums: .album
            case .playlists: .playlist
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var downloadManager = DownloadManager.shared
    @State private var kind: Kind = .albums
    @State private var searchText = ""
    @State private var items: [Kind: [BaseItemDto]] = [:]
    @State private var selection: [Kind: Set<String>] = [:]
    @State private var isLoading = true

    private var totalSelected: Int {
        selection.values.reduce(0) { $0 + $1.count }
    }

    private var downloadedGroupIds: Set<String> {
        Set(downloadManager.downloadedGroups.map(\.id))
    }

    private var visibleItems: [BaseItemDto] {
        let all = items[kind] ?? []
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return all }
        return all.filter { item in
            item.Name.localizedCaseInsensitiveContains(query)
                || (item.AlbumArtist?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if isLoading {
                    ProgressView().frame(maxWidth: .infinity)
                } else if visibleItems.isEmpty {
                    Text(searchText.isEmpty ? "Nothing here yet — sync your library first." : "No matches.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(visibleItems) { item in
                        row(for: item)
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                Picker("Show", selection: $kind) {
                    ForEach(Kind.allCases) { kind in
                        Text(kind.rawValue).tag(kind)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal)
                .padding(.vertical, 8)
                .background(.bar)
            }
            .searchable(text: $searchText, prompt: "Search \(kind.rawValue)")
            .navigationTitle("Quick Download")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(totalSelected > 0 ? "Download (\(totalSelected))" : "Download") {
                        Task { await startDownloads() }
                    }
                    .disabled(totalSelected == 0)
                }
                ToolbarItem(placement: .bottomBarIfAvailable) {
                    selectAllButton
                }
            }
        }
        .task { await load() }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 560)
        #endif
    }

    private func row(for item: BaseItemDto) -> some View {
        let isDownloaded = downloadedGroupIds.contains(item.Id)
        let isSelected = selection[kind]?.contains(item.Id) ?? false
        return Button {
            toggle(item.Id)
        } label: {
            HStack {
                LibraryItemRow(item: item)
                if isDownloaded {
                    Text("Downloaded")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDownloaded)
    }

    private var selectAllButton: some View {
        let selectable = visibleItems.map(\.Id).filter { !downloadedGroupIds.contains($0) }
        let allSelected = !selectable.isEmpty && selectable.allSatisfy { selection[kind]?.contains($0) ?? false }
        return Button(allSelected ? "Deselect All" : "Select All") {
            var set = selection[kind] ?? []
            if allSelected {
                set.subtract(selectable)
            } else {
                set.formUnion(selectable)
            }
            selection[kind] = set
        }
        .disabled(selectable.isEmpty)
    }

    private func toggle(_ id: String) {
        var set = selection[kind] ?? []
        if set.contains(id) {
            set.remove(id)
        } else {
            set.insert(id)
        }
        selection[kind] = set
    }

    private func load() async {
        guard let libraryId = JellyfinAPIClient.shared.selectedLibraryId else {
            isLoading = false
            return
        }
        let byName: (BaseItemDto, BaseItemDto) -> Bool = {
            $0.Name.localizedCaseInsensitiveCompare($1.Name) == .orderedAscending
        }
        items[.artists] = (await LibraryCache.shared.items(for: "artists:\(libraryId)") ?? []).sorted(by: byName)
        items[.albums] = (await LibraryCache.shared.items(for: "albums:\(libraryId)") ?? []).sorted(by: byName)
        items[.playlists] = (await LibraryCache.shared.items(for: "playlists") ?? []).sorted(by: byName)
        isLoading = false
    }

    /// Resolves every selection to its songs from the synced library cache — the same lists the
    /// artist/album/playlist pages download from — then hands them off as one batch.
    private func startDownloads() async {
        let libraryId = JellyfinAPIClient.shared.selectedLibraryId ?? ""
        let allSongs = await LibraryCache.shared.items(for: "songs:\(libraryId)") ?? []
        var batch: [(songs: [BaseItemDto], group: DownloadGroupInfo)] = []

        for kind in Kind.allCases {
            let selected = selection[kind] ?? []
            for item in (items[kind] ?? []) where selected.contains(item.Id) {
                let songs: [BaseItemDto]
                switch kind {
                case .artists:
                    songs = allSongs.filter { $0.AlbumArtist == item.Name }
                case .albums:
                    songs = await LibraryCache.shared.items(for: "albumSongs:\(item.Id)") ?? []
                case .playlists:
                    songs = await LibraryCache.shared.items(for: "playlistSongs:\(item.Id)") ?? []
                }
                batch.append((songs, DownloadGroupInfo(id: item.Id, kind: kind.groupKind, name: item.Name)))
            }
        }

        downloadManager.download(batch: batch)
        ToastCenter.shared.show("Downloading \(batch.count == 1 ? batch[0].group.name : "\(batch.count) items")")
        dismiss()
    }
}

private extension ToolbarItemPlacement {
    static var bottomBarIfAvailable: ToolbarItemPlacement {
        #if os(iOS)
        .bottomBar
        #else
        .automatic
        #endif
    }
}
