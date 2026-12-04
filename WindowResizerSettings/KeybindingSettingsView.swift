import SwiftUI
import AppKit

struct KeybindingSettingsView: View {
    @ObservedObject var configManager = KeybindingConfigManager.shared
    @State private var showingResetConfirmation = false

    var body: some View {
        VStack(spacing: 0) {
            // Header
            headerView

            Divider()
                .opacity(0.5)

            // Keybindings list
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(KeybindingAction.allCases, id: \.self) { action in
                        KeybindingRow(action: action, configManager: configManager)
                    }
                }
                .padding(.vertical, 8)
            }

            Divider()
                .opacity(0.5)

            // Footer with reset button
            footerView
        }
        .frame(width: 340, height: 612)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .confirmationDialog(
            "Reset all keybindings to defaults?",
            isPresented: $showingResetConfirmation,
            titleVisibility: .visible
        ) {
            Button("Reset to Defaults", role: .destructive) {
                configManager.resetToDefaults()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var headerView: some View {
        HStack {
            Image(systemName: "rectangle.split.2x1")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.tint)

            Text("WindowResizer")
                .font(.system(size: 15, weight: .semibold))

            Spacer()

            Text("Keybindings")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var footerView: some View {
        HStack {
            Button(action: {
                showingResetConfirmation = true
            }) {
                Label("Reset", systemImage: "arrow.counterclockwise")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)

            Spacer()

            Button(action: { NSApp.terminate(nil) }) {
                Label("Quit", systemImage: "power")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

struct KeybindingRow: View {
    let action: KeybindingAction
    @ObservedObject var configManager: KeybindingConfigManager
    @State private var isRecording = false
    @State private var justTaken = false

    private var isEnabled: Bool { configManager.isEnabled(action) }

    private var binding: Binding<Keybinding> {
        Binding(
            get: { configManager.binding(for: action) },
            set: { configManager.setBinding($0, for: action) }
        )
    }

    var body: some View {
        HStack(spacing: 12) {
            // Clicking the name turns the shortcut off (struck through) or back on.
            HStack(spacing: 12) {
                Image(systemName: action.icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(isEnabled ? .secondary : .tertiary)
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: 2) {
                    Text(action.displayName)
                        .font(.system(size: 13, weight: .medium))
                        .strikethrough(!isEnabled)
                        .foregroundStyle(isEnabled ? .primary : .tertiary)
                    // TEMPORARY, for checking snapshots; remove with the 520 -> 516 panel height.
                    if action == .restoreSnapshot, let snapshot = configManager.snapshot {
                        Text(snapshot.windows.count == 1 ? "1 window" : "\(snapshot.windows.count) windows")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()
            }
            .contentShape(Rectangle())
            .onTapGesture {
                guard !isRecording else { return }
                configManager.setEnabled(!isEnabled, for: action)
            }

            if action == .restoreSnapshot {
                Button(action: takeSnapshot) {
                    Image(systemName: justTaken ? "checkmark" : "camera")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(snapshotHelp)
            }

            KeybindingButton(
                keybinding: binding,
                isRecording: $isRecording,
                modifiersOnly: action.isModifierChord,
                conflict: { configManager.action(using: $0, otherThan: action)?.displayName }
            )
            .opacity(isEnabled || isRecording ? 1 : 0.4)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isRecording ? Color.accentColor.opacity(0.1) : Color.clear)
        )
    }

    // MARK: Snapshot

    private func takeSnapshot() {
        guard configManager.takeSnapshot() else {
            NSSound.beep()
            return
        }
        justTaken = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { justTaken = false }
    }

    private var snapshotHelp: String {
        guard let snapshot = configManager.snapshot else {
            return "Snapshot the windows on screen now"
        }
        var apps: [String] = []
        for window in snapshot.windows where !apps.contains(window.appName) { apps.append(window.appName) }
        return "Snapshot the windows on screen now, replacing this one: \(apps.joined(separator: ", "))"
    }
}
