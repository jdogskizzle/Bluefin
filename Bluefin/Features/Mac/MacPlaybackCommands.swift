//
//  MacPlaybackCommands.swift
//  Bluefin
//

#if os(macOS)
import SwiftUI

/// The menu bar's "Controls" menu, with Music for Mac's shortcuts.
struct MacPlaybackCommands: Commands {
    @FocusedBinding(\.macInspectorPanel) private var inspectorPanel

    var body: some Commands {
        CommandMenu("Controls") {
            // Space is handled by `AppDelegate`'s key monitor instead, so it still types into text fields.
            Button("Play / Pause  (Space)") { AudioPlayerManager.shared.togglePlayPause() }
            Button("Next") { AudioPlayerManager.shared.skipToNext() }
                .keyboardShortcut(.rightArrow, modifiers: .command)
            Button("Previous") { AudioPlayerManager.shared.skipToPrevious() }
                .keyboardShortcut(.leftArrow, modifiers: .command)

            Divider()

            Button("Increase Volume") {
                AudioPlayerManager.shared.volume = min(1, AudioPlayerManager.shared.volume + 0.1)
            }
            .keyboardShortcut(.upArrow, modifiers: .command)
            Button("Decrease Volume") {
                AudioPlayerManager.shared.volume = max(0, AudioPlayerManager.shared.volume - 0.1)
            }
            .keyboardShortcut(.downArrow, modifiers: .command)

            Divider()

            Button("Lyrics") { toggle(.lyrics) }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            Button("Up Next") { toggle(.queue) }
                .keyboardShortcut("u", modifiers: [.command, .option])
        }
    }

    private func toggle(_ panel: MacInspectorPanel) {
        inspectorPanel = inspectorPanel == panel ? nil : panel
    }
}
#endif
