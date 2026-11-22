//
//  EQDeviceProfilesView.swift
//  Bluefin
//
//  Created by Jacob Marcuson on 11/13/26.
//

import SwiftUI

/// Auto EQ's subpage of the Equalizer screen: the global on/off switch, the connected output, and
/// every other output Bluefin has seen, each with an assigned preset — see `EQDeviceProfileStore`.
struct EQDeviceProfilesView: View {
    @ObservedObject private var deviceStore = EQDeviceProfileStore.shared
    @ObservedObject private var eqSettings = EqualizerSettings.shared
    @State private var renamingDevice: EQDeviceProfile?
    @State private var renameText = ""

    private var otherDevices: [EQDeviceProfile] {
        deviceStore.devices.filter { $0.id != deviceStore.currentDeviceId }
    }

    var body: some View {
        List {
            Section {
                Toggle("Auto EQ", isOn: $deviceStore.isEnabled)
            } footer: {
                Text(deviceStore.isEnabled
                    ? "Switches to each device's preset whenever it connects. Presets you pick or save on the Equalizer screen are assigned to the connected device."
                    : "Off: the Equalizer keeps whatever preset you pick, no matter what's connected.")
            }

            Section("Connected") {
                if let device = deviceStore.currentDevice {
                    deviceRow(device, isCurrent: true)
                } else {
                    Text("No audio output detected")
                        .foregroundStyle(.secondary)
                }
            }

            if !otherDevices.isEmpty {
                Section {
                    ForEach(otherDevices) { device in
                        deviceRow(device, isCurrent: false)
                    }
                } header: {
                    Text("Other Devices")
                } footer: {
                    Text("Every device starts on \"Default\" (flat) until you assign it a preset. Swipe to rename or remove.")
                }
            }
        }
        .avoidsMiniPlayer()
        .navigationTitle("Auto EQ")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Rename Device", isPresented: Binding(
            get: { renamingDevice != nil },
            set: { if !$0 { renamingDevice = nil } }
        )) {
            TextField("Name", text: $renameText)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                if let renamingDevice {
                    deviceStore.rename(renamingDevice, to: renameText)
                }
            }
        }
    }

    private func deviceRow(_ device: EQDeviceProfile, isCurrent: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: device.icon)
                .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: 28)

            Text(device.name)

            Spacer()

            Menu {
                Button {
                    deviceStore.assignPreset(nil, to: device)
                } label: {
                    assignmentLabel("Default (Flat)", isSelected: device.presetId == nil)
                }
                ForEach(eqSettings.presets) { preset in
                    Button {
                        deviceStore.assignPreset(preset.id, to: device)
                    } label: {
                        assignmentLabel(preset.name, isSelected: device.presetId == preset.id)
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(assignmentName(for: device))
                        .font(.footnote)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2)
                }
                .foregroundStyle(.secondary)
            }
        }
        .swipeActions(edge: .leading) {
            Button {
                renameText = device.name
                renamingDevice = device
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            .tint(.blue)
        }
        .swipeActions(edge: .trailing) {
            // The connected device can't be removed — it'd just be re-registered on the next route change.
            if !isCurrent {
                Button(role: .destructive) {
                    deviceStore.remove(device)
                } label: {
                    Label("Remove", systemImage: "trash")
                }
            }
        }
    }

    @ViewBuilder
    private func assignmentLabel(_ name: String, isSelected: Bool) -> some View {
        if isSelected {
            Label(name, systemImage: "checkmark")
        } else {
            Text(name)
        }
    }

    private func assignmentName(for device: EQDeviceProfile) -> String {
        guard let presetId = device.presetId,
              let preset = eqSettings.presets.first(where: { $0.id == presetId }) else {
            return "Default"
        }
        return preset.name
    }
}
