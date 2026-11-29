//
//  MacRootView.swift
//  Bluefin
//

#if os(macOS)
import Combine
import SwiftUI

enum MacSidebarItem: Hashable {
    case home
    case search
    case library(LibraryRoute)
    case playlist(BaseItemDto)
}

enum MacInspectorPanel: Hashable {
    case lyrics, queue
}

/// The Mac window, laid out after Music for Mac: a sidebar (Home, Search, Library sections,
/// Playlists), the selected page filling the rest, a floating playback bar along the bottom, and
/// Lyrics/Queue in a trailing inspector.
struct MacRootView: View {
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var navigator = AppNavigator.shared
    @ObservedObject private var apiClient = JellyfinAPIClient.shared
    @State private var selection: MacSidebarItem? = .home
    @State private var inspectorPanel: MacInspectorPanel?

    var body: some View {
        NavigationSplitView {
            MacSidebar(selection: $selection)
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    if player.currentItem != nil {
                        MacPlaybackBar(inspectorPanel: $inspectorPanel)
                            .padding(.horizontal, 20)
                            .padding(.bottom, 16)
                    }
                }
        }
        .inspector(isPresented: Binding(
            get: { inspectorPanel != nil },
            set: { if !$0 { inspectorPanel = nil } }
        )) {
            MacInspector(panel: $inspectorPanel)
                .inspectorColumnWidth(min: 280, ideal: 320, max: 420)
        }
        .overlay(alignment: .bottom) { ToastOverlay() }
        .frame(minWidth: 900, minHeight: 560)
        .onChange(of: selection) { _, newValue in
            switch newValue {
            case .home: navigator.selectedTab = .home
            case .search: navigator.selectedTab = .search
            default:
                navigator.selectedTab = .library
                navigator.libraryPath = NavigationPath()
            }
        }
        .onAppear { navigator.selectedTab = .home }
        .focusedSceneValue(\.macInspectorPanel, $inspectorPanel)
    }

    @ViewBuilder
    private var detail: some View {
        switch selection ?? .home {
        case .home:
            HomeView()
        case .search:
            SearchView()
        case .library(let route):
            libraryStack(root: route)
        case .playlist(let playlist):
            libraryStack(root: .playlistSongs(playlist))
        }
    }

    private func libraryStack(root: LibraryRoute) -> some View {
        NavigationStack(path: $navigator.libraryPath) {
            Group {
                if apiClient.selectedLibraryId == nil {
                    ContentUnavailableView(
                        "No Music Library Selected",
                        systemImage: "music.note.list",
                        description: Text("Choose a music library in Settings (⌘,) to start browsing.")
                    )
                } else {
                    LibraryDestinationView(route: root)
                }
            }
            .navigationDestination(for: LibraryRoute.self) { route in
                LibraryDestinationView(route: route)
            }
            .navigationDestination(for: LidarrCalendarItem.self) { release in
                LidarrAlbumDetailView(release: release)
            }
        }
        .id(root)
    }
}

private struct MacInspector: View {
    @Binding var panel: MacInspectorPanel?

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: Binding(
                get: { panel ?? .queue },
                set: { panel = $0 }
            )) {
                Text("Lyrics").tag(MacInspectorPanel.lyrics)
                Text("Up Next").tag(MacInspectorPanel.queue)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(12)

            switch panel ?? .queue {
            case .lyrics: LyricsView()
            case .queue: QueueView()
            }
        }
    }
}

struct MacInspectorPanelKey: FocusedValueKey {
    typealias Value = Binding<MacInspectorPanel?>
}

extension FocusedValues {
    var macInspectorPanel: Binding<MacInspectorPanel?>? {
        get { self[MacInspectorPanelKey.self] }
        set { self[MacInspectorPanelKey.self] = newValue }
    }
}
#endif
