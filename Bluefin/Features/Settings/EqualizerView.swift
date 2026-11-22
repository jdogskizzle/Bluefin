//
//  EqualizerView.swift
//  Bluefin
//
//  Created by Jacob Marcuson on 8/21/26.
//

import SwiftUI

struct EqualizerView: View {
    @ObservedObject private var settings = EqualizerSettings.shared
    @ObservedObject private var deviceStore = EQDeviceProfileStore.shared
    @State private var showSaveAlert = false
    @State private var presetName = ""
    @State private var showPresetsSheet = false

    var body: some View {
        // Not a ScrollView: the vertical band sliders' drags would fight with scrolling.
        VStack(spacing: 20) {
            Toggle("Enable Equalizer", isOn: $settings.isEnabled)
                .padding(.horizontal)

            if deviceStore.isEnabled, let device = deviceStore.currentDevice {
                currentDeviceBanner(device)
            }

            presetStatus

            bandSliders

            HStack(spacing: 16) {
                Button("Reset") {
                    settings.resetToDefault()
                    deviceStore.assignToCurrentDevice(nil)
                }

                Spacer()

                Button {
                    presetName = ""
                    showSaveAlert = true
                } label: {
                    Label("Save as New", systemImage: "plus.circle")
                }

                Button {
                    showPresetsSheet = true
                } label: {
                    Label("Presets", systemImage: "list.bullet")
                }
            }
            .padding(.horizontal)

            NavigationLink {
                EQDeviceProfilesView()
            } label: {
                HStack {
                    Image(systemName: "wave.3.right")
                        .frame(width: 28)
                    Text("Auto EQ by Device")
                    Spacer()
                    Text(deviceStore.isEnabled ? "On" : "Off")
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding()
                .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .padding(.horizontal)

            Spacer()
        }
        .padding(.top)
        .avoidsMiniPlayer()
        .navigationTitle("Equalizer")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Save Preset", isPresented: $showSaveAlert) {
            TextField("Preset Name", text: $presetName)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                settings.savePreset(named: presetName)
                deviceStore.assignToCurrentDevice(settings.activePresetId)
            }
        }
        .sheet(isPresented: $showPresetsSheet) {
            EqualizerPresetsView()
        }
    }

    private func currentDeviceBanner(_ device: EQDeviceProfile) -> some View {
        HStack(spacing: 12) {
            Image(systemName: device.icon)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text("Connected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(device.name)
                    .font(.subheadline.weight(.medium))
            }
            Spacer()
            Text("Auto EQ")
                .font(.caption.weight(.medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.tint.opacity(0.15), in: Capsule())
                .foregroundStyle(.tint)
        }
        .padding()
        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal)
    }

    private var presetStatus: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Preset")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Text(settings.activePreset?.name ?? (settings.gains == EqualizerBands.flatGains ? "Flat" : "Custom"))
                        .font(.headline)
                    if settings.hasUnsavedChanges {
                        Text("Edited")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.2), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                }
            }
            Spacer()
            if settings.hasUnsavedChanges {
                Button("Cancel") {
                    settings.discardChanges()
                }
                .buttonStyle(.bordered)
                Button("Save") {
                    settings.saveChangesToActivePreset()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal)
        .frame(minHeight: 44)
        .animation(.default, value: settings.hasUnsavedChanges)
    }

    private var bandSliders: some View {
        HStack(alignment: .bottom, spacing: 10) {
            ForEach(EqualizerBands.frequencies.indices, id: \.self) { index in
                VStack(spacing: 6) {
                    Text(gainLabel(for: settings.gains[index]))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(height: 14)

                    VerticalEQSlider(
                        value: $settings.gains[index],
                        range: EqualizerBands.gainRange
                    )
                    .frame(height: 180)

                    Text(frequencyLabel(for: EqualizerBands.frequencies[index]))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 12)
        .disabled(!settings.isEnabled)
        .opacity(settings.isEnabled ? 1 : 0.4)
    }

    private func gainLabel(for value: Double) -> String {
        if value == 0 { return "0" }
        return value > 0 ? String(format: "+%.1f", value) : String(format: "%.1f", value)
    }

    private func frequencyLabel(for frequency: Double) -> String {
        frequency >= 1000 ? "\(Int(frequency / 1000))k" : "\(Int(frequency))"
    }
}

struct EqualizerPresetsView: View {
    @ObservedObject private var settings = EqualizerSettings.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if settings.presets.isEmpty {
                    ContentUnavailableView(
                        "No Presets",
                        systemImage: "slider.horizontal.3",
                        description: Text("Save your current EQ settings as a preset to see it here.")
                    )
                } else {
                    List {
                        ForEach(settings.presets) { preset in
                            Button {
                                settings.loadPreset(preset)
                                EQDeviceProfileStore.shared.assignToCurrentDevice(preset.id)
                                dismiss()
                            } label: {
                                HStack {
                                    Text(preset.name)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if settings.activePresetId == preset.id {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(.blue)
                                    }
                                }
                            }
                            .swipeActions {
                                Button(role: .destructive) {
                                    settings.deletePreset(preset)
                                } label: {
                                    Image(systemName: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Presets")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
