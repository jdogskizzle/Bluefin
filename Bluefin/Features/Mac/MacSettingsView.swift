//
//  MacSettingsView.swift
//  Bluefin
//

#if os(macOS)
import Combine
import SwiftUI

/// The Settings window (⌘,), split into tabs the way Mac apps usually do, covering the same
/// settings as the iPhone app's Settings tab.
struct MacSettingsView: View {
    var body: some View {
        TabView {
            MacGeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            MacPlaybackSettings()
                .tabItem { Label("Playback", systemImage: "play.circle") }
            MacStorageSettings()
                .tabItem { Label("Storage", systemImage: "internaldrive") }
            MacIntegrationSettings()
                .tabItem { Label("Integrations", systemImage: "puzzlepiece.extension") }
        }
        .frame(width: 560, height: 520)
    }
}

/// The music-library picker on its own, shared by the General tab and the main window's
/// "choose a library" screen.
struct MacLibraryPicker: View {
    @ObservedObject var viewModel: SettingsViewModel
    @ObservedObject private var apiClient = JellyfinAPIClient.shared

    var body: some View {
        if viewModel.isLoading {
            ProgressView()
        } else if let error = viewModel.errorMessage {
            Text(error).foregroundStyle(.secondary)
        } else if viewModel.musicLibraries.isEmpty {
            Text("No music libraries found on this server.").foregroundStyle(.secondary)
        } else {
            Picker("Music Library", selection: Binding(
                get: { apiClient.selectedLibraryId },
                set: { id in
                    if let library = viewModel.musicLibraries.first(where: { $0.Id == id }) {
                        viewModel.select(library)
                    }
                }
            )) {
                if apiClient.selectedLibraryId == nil {
                    Text("Choose…").tag(String?.none)
                }
                ForEach(viewModel.musicLibraries) { library in
                    Text(library.Name).tag(Optional(library.Id))
                }
            }
        }
    }
}

private struct MacGeneralSettings: View {
    @StateObject private var viewModel = SettingsViewModel(apiClient: .shared)
    @ObservedObject private var apiClient = JellyfinAPIClient.shared
    @ObservedObject private var syncManager = LibrarySyncManager.shared
    @State private var showSync = false

    var body: some View {
        Form {
            Section("Music Library") {
                MacLibraryPicker(viewModel: viewModel)
                if apiClient.selectedLibraryId != nil {
                    LabeledContent("Artists", value: "\(viewModel.artistCount)")
                    LabeledContent("Albums", value: "\(viewModel.albumCount)")
                    LabeledContent("Songs", value: "\(viewModel.songCount)")
                    LabeledContent("Playlists", value: "\(viewModel.playlistCount)")
                }
            }

            Section("Library Sync") {
                LabeledContent("Last Synced") {
                    Text(syncManager.lastSyncedAt?.formatted(date: .abbreviated, time: .shortened) ?? "Never")
                }
                Button("Sync Library…") { showSync = true }
                    .disabled(apiClient.selectedLibraryId == nil)
            }

            Section("Account") {
                if let serverURL = apiClient.serverURL {
                    LabeledContent("Server", value: serverURL.absoluteString)
                }
                Button("Sign Out", role: .destructive) { viewModel.signOut() }
            }
        }
        .formStyle(.grouped)
        .task {
            await viewModel.loadLibraries()
            await viewModel.refreshLibraryCounts()
        }
        .onChange(of: apiClient.selectedLibraryId) { _, _ in
            Task { await viewModel.refreshLibraryCounts() }
        }
        .sheet(isPresented: $showSync) {
            LibrarySyncView()
                .frame(minWidth: 420, minHeight: 360)
        }
        .onChange(of: showSync) { _, isShowing in
            guard !isShowing else { return }
            Task { await viewModel.refreshLibraryCounts() }
        }
    }
}

private struct MacPlaybackSettings: View {
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink("Equalizer") { EqualizerView() }
                    NavigationLink("Quality") { QualitySettingsView() }
                }
            }
            .formStyle(.grouped)
        }
    }
}

private struct MacStorageSettings: View {
    @StateObject private var viewModel = SettingsViewModel(apiClient: .shared)
    @State private var showClearDownloadsConfirmation = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Cached Audio", value: viewModel.formattedCacheSize)
                LabeledContent("Cached Library", value: viewModel.formattedLibrarySize)
                LabeledContent("Downloaded Songs", value: "\(viewModel.downloadedSongCount)")
                LabeledContent("Downloads Size", value: viewModel.formattedDownloadsSize)
            }

            Section {
                Picker("Cache Limit", selection: $viewModel.cacheLimitBytes) {
                    Text("1 GB").tag(Int64(1_000_000_000))
                    Text("2 GB").tag(Int64(2_000_000_000))
                    Text("5 GB").tag(Int64(5_000_000_000))
                    Text("10 GB").tag(Int64(10_000_000_000))
                }
                Picker("Pre-cache Ahead", selection: $viewModel.preCacheLookahead) {
                    Text("5 tracks").tag(5)
                    Text("10 tracks").tag(10)
                    Text("15 tracks").tag(15)
                    Text("20 tracks").tag(20)
                }
            } footer: {
                Text("Clearing the audio cache only removes opportunistically cached audio, not songs you've explicitly downloaded.")
            }

            Section {
                HStack {
                    Button("Clear Audio Cache", role: .destructive) {
                        Task { await viewModel.clearCache() }
                    }
                    .disabled(viewModel.isClearingCache || viewModel.cacheSizeBytes == 0)
                    Button("Clear Downloads…", role: .destructive) {
                        showClearDownloadsConfirmation = true
                    }
                    .disabled(viewModel.isClearingDownloads || viewModel.downloadsSizeBytes == 0)
                }
            }
        }
        .formStyle(.grouped)
        .task {
            await viewModel.refreshCacheSize()
            await viewModel.refreshLibrarySize()
            await viewModel.refreshDownloadsSize()
        }
        .confirmationDialog("Clear all downloads?", isPresented: $showClearDownloadsConfirmation) {
            Button("Clear Downloads", role: .destructive) {
                Task { await viewModel.clearDownloads() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes every downloaded song from this Mac. This can't be undone.")
        }
    }
}

private struct MacIntegrationSettings: View {
    @ObservedObject private var lidarrClient = LidarrAPIClient.shared
    @ObservedObject private var ticketmasterClient = TicketmasterAPIClient.shared

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink { LidarrSettingsView() } label: {
                        LabeledContent("Lidarr", value: lidarrClient.isConnected ? "Connected" : "Not Connected")
                    }
                    NavigationLink { TicketmasterSettingsView() } label: {
                        LabeledContent("Ticketmaster", value: ticketmasterClient.isConnected ? "Connected" : "Not Connected")
                    }
                }
            }
            .formStyle(.grouped)
        }
    }
}

/// Shown in the main window in place of every page until a library is chosen — picking one
/// here is the same as picking it in Settings.
struct MacChooseLibraryView: View {
    @StateObject private var viewModel = SettingsViewModel(apiClient: .shared)

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "music.note.house")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text("Choose a Music Library")
                .font(.title2.weight(.semibold))
            Text("Pick which Jellyfin library Bluefin should browse. You can change it later in Settings (⌘,).")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            MacLibraryPicker(viewModel: viewModel)
                .labelsHidden()
                .frame(maxWidth: 260)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await viewModel.loadLibraries() }
    }
}

/// Shown once a library is chosen but has never been synced — every page reads from the synced
/// cache, so they'd all be empty until this runs.
struct MacSyncPromptView: View {
    @State private var showSync = false

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text("Sync Your Library")
                .font(.title2.weight(.semibold))
            Text("Bluefin downloads your library's artists, albums, songs and playlists once so browsing is instant.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            Button("Sync Library") { showSync = true }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $showSync) {
            LibrarySyncView()
                .frame(minWidth: 420, minHeight: 360)
        }
    }
}
#endif
