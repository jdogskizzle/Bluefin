//
//  MacSidebar.swift
//  Bluefin
//

#if os(macOS)
import Combine
import SwiftUI

struct MacSidebar: View {
    @Binding var selection: MacSidebarItem?
    @State private var playlists: [BaseItemDto] = []

    private let librarySections: [(title: String, icon: String, route: LibraryRoute)] = [
        ("Artists", "music.mic", .artists),
        ("Albums", "square.stack", .albums),
        ("Songs", "music.note", .songs),
        ("Genres", "guitars", .genres),
        ("Favorites", "heart", .favorites),
        ("Downloads", "arrow.down.circle", .downloads),
    ]

    var body: some View {
        List(selection: $selection) {
            Label("Home", systemImage: "house")
                .tag(MacSidebarItem.home)
            Label("Search", systemImage: "magnifyingglass")
                .tag(MacSidebarItem.search)

            Section("Library") {
                ForEach(librarySections, id: \.title) { section in
                    Label(section.title, systemImage: section.icon)
                        .tag(MacSidebarItem.library(section.route))
                }
            }

            Section("Playlists") {
                Label("All Playlists", systemImage: "square.grid.2x2")
                    .tag(MacSidebarItem.library(.playlists))
                ForEach(playlists) { playlist in
                    Label(playlist.Name, systemImage: "music.note.list")
                        .lineLimit(1)
                        .tag(MacSidebarItem.playlist(playlist))
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            SettingsLink {
                Label("Settings", systemImage: "gearshape")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .task { await loadPlaylists() }
        .onReceive(LibraryCacheChangeCenter.didChange.filter { $0 == "playlists" }) { _ in
            Task { await loadPlaylists() }
        }
    }

    private func loadPlaylists() async {
        playlists = await LibraryCache.shared.items(for: "playlists") ?? []
    }
}
#endif
