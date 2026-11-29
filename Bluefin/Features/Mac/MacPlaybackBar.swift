//
//  MacPlaybackBar.swift
//  Bluefin
//

#if os(macOS)
import Combine
import SwiftUI

/// The floating glass playback bar along the bottom of the window: now playing on the left,
/// transport and scrubber in the middle, volume/AirPlay/Lyrics/Up Next on the right.
struct MacPlaybackBar: View {
    @Binding var inspectorPanel: MacInspectorPanel?
    @ObservedObject private var player = AudioPlayerManager.shared
    @State private var isScrubbing = false
    @State private var scrubTime: TimeInterval = 0

    static let height: CGFloat = 64

    /// Always on screen, like Music for Mac — with nothing loaded it reads "Not Playing" and the
    /// transport is disabled.
    var body: some View {
        let item = player.currentItem
        HStack(spacing: 16) {
            nowPlaying(item)
                .frame(minWidth: 180, maxWidth: 280, alignment: .leading)

            Spacer(minLength: 8)

            VStack(spacing: 4) {
                transport
                scrubber(for: item)
            }
            .frame(minWidth: 260, maxWidth: 460)
            .disabled(item == nil)

            Spacer(minLength: 8)

            trailingControls
                .frame(minWidth: 180, maxWidth: 280, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .frame(height: Self.height)
        .modifier(BarBackground())
    }

    private func nowPlaying(_ item: BaseItemDto?) -> some View {
        HStack(spacing: 10) {
            Group {
                if let item {
                    CachedAsyncImage(itemId: item.artworkItemId) { image in
                        image.resizable().aspectRatio(contentMode: .fill)
                    } placeholder: {
                        artworkPlaceholder
                    }
                } else {
                    artworkPlaceholder
                }
            }
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 2) {
                Text(item?.Name ?? "Not Playing")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(item == nil ? .secondary : .primary)
                    .lineLimit(1)
                if let artist = item?.AlbumArtist ?? item?.Artists?.first {
                    Text(artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    private var artworkPlaceholder: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(Color.secondary.opacity(0.15))
            .overlay(Image(systemName: "music.note").foregroundStyle(.secondary))
    }

    private var transport: some View {
        HStack(spacing: 22) {
            Button { player.skipToPrevious() } label: {
                Image(systemName: "backward.fill")
            }
            .help("Previous")

            Button { player.togglePlayPause() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title2)
                    .frame(width: 24)
            }
            .help(player.isPlaying ? "Pause" : "Play")

            Button { player.skipToNext() } label: {
                Image(systemName: "forward.fill")
            }
            .help("Next")
        }
        .buttonStyle(.plain)
        .font(.title3)
    }

    private func scrubber(for item: BaseItemDto?) -> some View {
        let duration = Double(item?.RunTimeTicks ?? 0) / 10_000_000
        return HStack(spacing: 8) {
            Text(formatted(isScrubbing ? scrubTime : player.currentTime))
                .frame(width: 38, alignment: .trailing)
            if player.isLoadingTrack {
                ProgressView()
                    .progressViewStyle(.linear)
                    .frame(maxWidth: .infinity)
            } else {
                Slider(
                    value: Binding(
                        get: { isScrubbing ? scrubTime : player.currentTime },
                        set: { scrubTime = $0 }
                    ),
                    in: 0...max(duration, 1),
                    onEditingChanged: { editing in
                        if editing { scrubTime = player.currentTime }
                        isScrubbing = editing
                        if !editing { player.seek(to: scrubTime) }
                    }
                )
                .controlSize(.mini)
            }
            Text(formatted(duration))
                .frame(width: 38, alignment: .leading)
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
    }

    private var trailingControls: some View {
        HStack(spacing: 12) {
            Image(systemName: player.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .foregroundStyle(.secondary)
                .frame(width: 18)
            Slider(value: $player.volume, in: 0...1)
                .controlSize(.mini)
                .frame(width: 90)

            RoutePickerView()
                .frame(width: 22, height: 22)
                .help("AirPlay")

            panelButton(.lyrics, systemImage: "quote.bubble", help: "Lyrics")
            panelButton(.queue, systemImage: "list.bullet", help: "Up Next")
        }
    }

    private func panelButton(_ panel: MacInspectorPanel, systemImage: String, help: String) -> some View {
        Button {
            inspectorPanel = inspectorPanel == panel ? nil : panel
        } label: {
            Image(systemName: systemImage)
                .foregroundStyle(inspectorPanel == panel ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func formatted(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct BarBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: .capsule)
        } else {
            content.background(.regularMaterial, in: Capsule())
        }
    }
}
#endif
