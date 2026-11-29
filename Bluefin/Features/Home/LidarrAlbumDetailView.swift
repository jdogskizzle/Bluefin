//
//  LidarrAlbumDetailView.swift
//  Bluefin
//
//  Created by Jacob Marcuson on 8/21/26.
//

import SwiftUI

/// Shows the track listing Lidarr already knows about for an upcoming/unreleased album. The album
/// isn't in the Jellyfin library yet, so there's no audio to play — rows are plain (non-tappable,
/// no swipe/context actions) and rendered at reduced opacity to read as unavailable rather than
/// implying they behave like a normal song row elsewhere in the app.
struct LidarrAlbumDetailView: View {
    let release: LidarrCalendarItem
    @ObservedObject private var client = LidarrAPIClient.shared
    @ObservedObject private var releaseCache = LidarrReleaseCache.shared
    @State private var artist: BaseItemDto?

    private var tracks: [LidarrTrack] { releaseCache.tracks(forAlbumId: release.id) ?? [] }
    private var isLoading: Bool { releaseCache.tracks(forAlbumId: release.id) == nil }

    var body: some View {
        List {
            Section {
                header
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
            }

            Section {
                if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                } else if tracks.isEmpty {
                    Text("No track list available yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(tracks) { track in
                        trackRow(track)
                    }
                }
            } footer: {
                Text("This album isn't in your library yet, so it can't be played.")
            }
        }
        .listStyle(.plain)
        .avoidsMiniPlayer()
        .navigationTitle("")
        .inlineNavigationTitle()
        .task {
            await resolveArtist()
        }
    }

    @ViewBuilder
    private var header: some View {
        if let artist {
            artworkAndTitle
                .contentShape(Rectangle())
                .onTapGesture {
                    AppNavigator.shared.navigate(to: .artistAlbums(artist))
                }
        } else {
            artworkAndTitle
        }
    }

    private var artworkAndTitle: some View {
        #if os(macOS)
        // Music for Mac style: modest artwork on the left, title beside it.
        HStack(alignment: .bottom, spacing: 24) {
            artwork
                .frame(width: 220, height: 220)
            VStack(alignment: .leading, spacing: 4) {
                Text(release.title)
                    .font(.largeTitle.weight(.bold))
                    .lineLimit(2)
                Text(release.artistName)
                    .font(.title3)
                    .foregroundStyle(artist == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                if let releaseDate = release.releaseDate {
                    Text("Releases \(releaseDate.formatted(date: .abbreviated, time: .omitted))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(24)
        #else
        VStack(spacing: 8) {
            artwork
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 32)

            VStack(spacing: 2) {
                Text(release.title)
                    .font(.title2)
                    .fontWeight(.bold)
                    .multilineTextAlignment(.center)
                Text(release.artistName)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if let releaseDate = release.releaseDate {
                    Text("Releases \(releaseDate.formatted(date: .abbreviated, time: .omitted))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                }
            }
            .padding(.horizontal)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        #endif
    }

    private var artwork: some View {
        CachedRemoteImage(url: release.coverImageURL(serverURL: client.serverURL, apiKey: client.apiKey)) { image in
            image.resizable().aspectRatio(contentMode: .fill)
        } placeholder: {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.secondary.opacity(0.15))
                .overlay(Image(systemName: "opticaldisc").font(.largeTitle).foregroundStyle(.secondary))
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func resolveArtist() async {
        guard let libraryId = JellyfinAPIClient.shared.selectedLibraryId,
              let artists = await LibraryCache.shared.items(for: "artists:\(libraryId)") else {
            return
        }
        artist = artists.first { $0.Name == release.artistName }
    }

    private func trackRow(_ track: LidarrTrack) -> some View {
        HStack(spacing: 12) {
            Text(track.trackNumber ?? "")
                .font(.subheadline)
                .lineLimit(1)
                .frame(minWidth: 24, alignment: .trailing)

            Text(track.title)
                .font(.body)
                .lineLimit(1)

            Spacer()

            if let duration = track.formattedDuration {
                Text(duration)
                    .font(.subheadline)
            }
        }
        .foregroundStyle(.secondary)
        .opacity(0.5)
    }
}
