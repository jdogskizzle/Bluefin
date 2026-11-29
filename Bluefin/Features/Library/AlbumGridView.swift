//
//  AlbumGridView.swift
//  Bluefin
//
//  Created by Jacob Marcuson on 8/19/26.
//

import Combine
import SwiftUI

enum AlbumGridSubtitle {
    case year
    case artist
}

struct AlbumGridView: View {
    let title: String
    let subtitle: AlbumGridSubtitle
    let bannerItemId: String?
    @StateObject private var viewModel: LibraryListViewModel
    @ObservedObject private var sortPreference = AlbumSortPreference.shared
    @ObservedObject private var librarySortPreference = AlbumLibrarySortPreference.shared
    @ObservedObject private var releaseCache = LidarrReleaseCache.shared
    @State private var artistSongs: [BaseItemDto] = []
    @State private var showRemoveDownloadConfirmation = false

    #if os(macOS)
    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 190), spacing: 20)]
    #else
    private let columns = [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)]
    #endif

    /// Only an artist's own albums page (identified by having a banner) sorts by release date via
    /// `AlbumSortPreference` — the plain top-level Albums grid has its own, separate sort options
    /// (see `AlbumLibrarySortPreference`) and is the only one of the two with year-grouped sections.
    private var isArtistPage: Bool { bannerItemId != nil }

    /// Only meaningful (and only ever read) when `isArtistPage` is true — `bannerItemId` is the
    /// artist's own id in that case, so the `?? ""` fallback is never actually exercised.
    private var artistGroupInfo: DownloadGroupInfo {
        DownloadGroupInfo(id: bannerItemId ?? "", kind: .artist, name: title)
    }

    private var displayedItems: [BaseItemDto] {
        if isArtistPage {
            return viewModel.items.sorted { lhs, rhs in
                let lhsDate = releaseDateKey(for: lhs)
                let rhsDate = releaseDateKey(for: rhs)
                guard lhsDate != rhsDate else {
                    // Same key (e.g. neither has any date info at all) — fall back to name so the
                    // order is at least deterministic rather than whatever the sync happened to store.
                    return lhs.Name < rhs.Name
                }
                return sortPreference.sortOrder == .releaseDateAscending ? lhsDate < rhsDate : lhsDate > rhsDate
            }
        }

        switch librarySortPreference.sortOrder {
        case .title:
            return viewModel.items.sorted { $0.Name.localizedCaseInsensitiveCompare($1.Name) == .orderedAscending }
        case .releaseDateAscending, .releaseDateDescending:
            return viewModel.items.sorted { lhs, rhs in
                let lhsDate = releaseDateKey(for: lhs)
                let rhsDate = releaseDateKey(for: rhs)
                guard lhsDate != rhsDate else {
                    return lhs.Name.localizedCaseInsensitiveCompare(rhs.Name) == .orderedAscending
                }
                return librarySortPreference.sortOrder == .releaseDateAscending ? lhsDate < rhsDate : lhsDate > rhsDate
            }
        case .artistName:
            return viewModel.items.sorted { lhs, rhs in
                let comparison = (lhs.AlbumArtist ?? "").localizedCaseInsensitiveCompare(rhs.AlbumArtist ?? "")
                guard comparison != .orderedSame else {
                    return lhs.Name.localizedCaseInsensitiveCompare(rhs.Name) == .orderedAscending
                }
                return comparison == .orderedAscending
            }
        }
    }

    private var isSortedByReleaseDate: Bool {
        !isArtistPage
            && (librarySortPreference.sortOrder == .releaseDateAscending || librarySortPreference.sortOrder == .releaseDateDescending)
    }

    /// Consecutive runs of `displayedItems` grouped by release year — only meaningful on the
    /// top-level Albums grid while sorted by release date, since that's the only order where
    /// same-year albums actually land next to each other. Albums with no date info at all (see
    /// `releaseDateKey`) group together as "Unknown" rather than being scattered by fallback name
    /// order.
    private var yearGroupedItems: [(year: String, items: [BaseItemDto])] {
        var result: [(year: String, items: [BaseItemDto])] = []
        for item in displayedItems {
            let year = Self.yearLabel(for: releaseDateKey(for: item))
            if let lastIndex = result.indices.last, result[lastIndex].year == year {
                result[lastIndex].items.append(item)
            } else {
                result.append((year, [item]))
            }
        }
        return result
    }

    private static func yearLabel(for date: Date) -> String {
        date == .distantPast ? "Unknown" : String(Calendar(identifier: .gregorian).component(.year, from: date))
    }

    /// The precise `premiereDate` when available; otherwise January 1st of `ProductionYear` as a
    /// coarser fallback, so albums missing a precise date still land in roughly the right place
    /// rather than being pushed to one end of the list. `ProductionYear` alone isn't precise enough
    /// on its own — two albums released in the same year would otherwise tie and fall back to
    /// whatever order the sync happened to store them in.
    private var artistUpcomingReleases: [LidarrCalendarItem] {
        guard isArtistPage else { return [] }
        return releaseCache.upcomingReleases.filter { $0.artistName == title }
    }

    private func releaseDateKey(for album: BaseItemDto) -> Date {
        if let premiereDate = album.premiereDate {
            return premiereDate
        }
        if let year = album.ProductionYear {
            return Calendar(identifier: .gregorian).date(from: DateComponents(year: year, month: 1, day: 1)) ?? .distantPast
        }
        return .distantPast
    }

    init(title: String, subtitle: AlbumGridSubtitle, bannerItemId: String? = nil, cacheKey: String) {
        self.title = title
        self.subtitle = subtitle
        self.bannerItemId = bannerItemId
        _viewModel = StateObject(wrappedValue: LibraryListViewModel(cacheKey: cacheKey))
    }

    var body: some View {
        Group {
            if !viewModel.hasSynced {
                NotSyncedView(itemsDescription: "albums")
            } else if viewModel.items.isEmpty {
                ContentUnavailableView("No Albums", systemImage: "square.stack")
            } else {
                ScrollView {
                    if let bannerItemId {
                        banner(itemId: bannerItemId)
                    }
                    if !artistUpcomingReleases.isEmpty {
                        LidarrUpcomingReleasesSection(title: "Upcoming Releases", releases: artistUpcomingReleases)
                            .padding(.horizontal)
                            .padding(.top, 12)
                    }
                    LazyVGrid(columns: columns, spacing: 24) {
                        gridContent
                    }
                    .padding()
                }
                .scrollIndicators(.hidden)
                .ignoresSafeArea(edges: bannerItemId != nil ? .top : [])
                .avoidsMiniPlayer()
            }
        }
        .navigationTitle(bannerItemId != nil ? "" : title)
        .inlineNavigationTitle(bannerItemId != nil)
        .navigationBarBackgroundHidden(bannerItemId != nil)
        .toolbar {
            ToolbarItem(placement: .trailingBar) {
                if isArtistPage {
                    artistMenu
                } else {
                    libraryMenu
                }
            }
        }
        .confirmRemoveDownload(songs: artistSongs, group: artistGroupInfo, isPresented: $showRemoveDownloadConfirmation)
        .task {
            await viewModel.load()
        }
        .task {
            await loadArtistSongs()
        }
    }

    private var artistMenu: some View {
        Menu {
            Picker("Sort", selection: $sortPreference.sortOrder) {
                Text("Release Date (Oldest First)").tag(AlbumSortOrder.releaseDateAscending)
                Text("Release Date (Newest First)").tag(AlbumSortOrder.releaseDateDescending)
            }
            ContainerDownloadButton(songs: artistSongs, group: artistGroupInfo, showRemoveConfirmation: $showRemoveDownloadConfirmation)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
    }

    private var libraryMenu: some View {
        Menu {
            Picker("Sort", selection: $librarySortPreference.sortOrder) {
                Text("Title").tag(AlbumLibrarySortOrder.title)
                Text("Release Date (Oldest First)").tag(AlbumLibrarySortOrder.releaseDateAscending)
                Text("Release Date (Newest First)").tag(AlbumLibrarySortOrder.releaseDateDescending)
                Text("Artist Name").tag(AlbumLibrarySortOrder.artistName)
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
    }

    /// A flat grid when not on the top-level Albums page, or sorted by title/artist name there;
    /// grouped into `Section`s with a year header when the Albums page is sorted by release date,
    /// so albums released the same year are visually set apart from the next/previous year's.
    @ViewBuilder
    private var gridContent: some View {
        if isSortedByReleaseDate {
            ForEach(yearGroupedItems, id: \.year) { group in
                Section {
                    ForEach(group.items) { album in
                        albumCell(album)
                    }
                } header: {
                    Text(group.year)
                        .font(.headline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } else {
            ForEach(displayedItems) { album in
                albumCell(album)
            }
        }
    }

    private func albumCell(_ album: BaseItemDto) -> some View {
        NavigationLink(value: LibraryRoute.albumSongs(album)) {
            AlbumGridCell(album: album, subtitle: subtitle)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                Task { await addToQueue(album) }
            } label: {
                Label("Add to Queue", systemImage: "text.insert")
            }
        }
    }

    private func addToQueue(_ album: BaseItemDto) async {
        guard let songs = await LibraryCache.shared.items(for: "albumSongs:\(album.Id)") else { return }
        AudioPlayerManager.shared.addToSubqueue(songs)
    }

    private func loadArtistSongs() async {
        guard isArtistPage, let libraryId = JellyfinAPIClient.shared.selectedLibraryId,
              let songs = await LibraryCache.shared.items(for: "songs:\(libraryId)") else {
            return
        }
        artistSongs = songs.filter { $0.AlbumArtist == title }
    }

    @ViewBuilder
    private func banner(itemId: String) -> some View {
        ZStack(alignment: .bottomLeading) {
            CachedAsyncImage(itemId: itemId, imageType: "Backdrop") { image in
                image
                    .resizable()
                    .scaledToFit()
            } placeholder: {
                Rectangle()
                    .fill(Color.secondary.opacity(0.15))
                    .overlay {
                        Image(systemName: "music.mic")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                    }
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipped()

            LinearGradient(
                colors: [.clear, .black.opacity(0.7)],
                startPoint: .center,
                endPoint: .bottom
            )

            Text(title)
                .font(.largeTitle.bold())
                .foregroundStyle(.white)
                .lineLimit(2)
                .padding()
        }
        .frame(maxWidth: .infinity)
    }
}

struct AlbumGridCell: View {
    let album: BaseItemDto
    let subtitle: AlbumGridSubtitle

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            CachedAsyncImage(itemId: album.Id) { image in
                image.resizable().aspectRatio(contentMode: .fill)
            } placeholder: {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.secondary.opacity(0.15))
                    .overlay(Image(systemName: "square.stack").foregroundStyle(.secondary))
            }
            .aspectRatio(1, contentMode: .fill)
            .clipShape(RoundedRectangle(cornerRadius: 8))

            Text(album.Name)
                .font(.subheadline)
                .fontWeight(.medium)
                .foregroundStyle(.primary)
                .lineLimit(1)

            Text(subtitleText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private var subtitleText: String {
        switch subtitle {
        case .year: return album.ProductionYear.map(String.init) ?? " "
        case .artist: return album.AlbumArtist ?? " "
        }
    }
}
