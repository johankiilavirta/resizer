import SwiftUI
import AppKit
import ServiceManagement

struct KeybindingSettingsView: View {
    @ObservedObject var configManager = KeybindingConfigManager.shared
    @State private var showingResetConfirmation = false
    @State private var accessibilityTrusted = WindowResizerServiceIsAccessibilityTrusted()
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(spacing: 0) {
            headerView

            Divider()
                .opacity(0.5)

            if !accessibilityTrusted {
                accessibilityBanner
                Divider()
                    .opacity(0.5)
            }

            VStack(spacing: 2) {
                ForEach(KeybindingAction.allCases, id: \.self) { action in
                    KeybindingRow(action: action, configManager: configManager)
                }
            }
            .padding(.vertical, 8)

            Divider()
                .opacity(0.5)

            launchAtLoginRow

            Divider()
                .opacity(0.5)

            footerView
        }
        .frame(width: 340)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .onAppear {
            accessibilityTrusted = WindowResizerServiceIsAccessibilityTrusted()
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
        .task(id: accessibilityTrusted) {
            while !accessibilityTrusted && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                accessibilityTrusted = WindowResizerServiceIsAccessibilityTrusted()
            }
        }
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

    private var accessibilityBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13))
                .foregroundStyle(.orange)

            Text("Accessibility access required")
                .font(.system(size: 12, weight: .medium))

            Spacer()

            Button("Open Settings") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                    NSWorkspace.shared.open(url)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.orange.opacity(0.1))
    }

    private var launchAtLoginRow: some View {
        HStack {
            Text("Launch at Login")
                .font(.system(size: 13, weight: .medium))
            Spacer()
            Toggle("", isOn: Binding(
                get: { launchAtLogin },
                set: { setLaunchAtLogin($0) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            if SMAppService.mainApp.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            }
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    private var footerView: some View {
        HStack {
            footerButton("Reset", "arrow.counterclockwise") { showingResetConfirmation = true }
            Spacer()
            footerButton("Quit", "power") { NSApp.terminate(nil) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func footerButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 12, weight: .medium))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
    }
}

struct KeybindingRow: View {
    let action: KeybindingAction
    @ObservedObject var configManager: KeybindingConfigManager
    @State private var isRecording = false
    @State private var justTaken = false

    private var isEnabled: Bool { configManager.config.isEnabled(action) }

    private var binding: Binding<Keybinding> {
        Binding(
            get: { configManager.config.binding(for: action) },
            set: { configManager.config.setBinding($0, for: action) }
        )
    }

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: action.icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(isEnabled ? .secondary : .tertiary)
                    .frame(width: 24)

                Text(action.displayName)
                    .font(.system(size: 13, weight: .medium))
                    .strikethrough(!isEnabled)
                    .foregroundStyle(isEnabled ? .primary : .tertiary)

                Spacer()
            }
            .contentShape(Rectangle())
            .onTapGesture {
                guard !isRecording else { return }
                configManager.config.setEnabled(!isEnabled, for: action)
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
                conflict: { configManager.config.action(using: $0, otherThan: action)?.displayName }
            )
            .opacity(isEnabled || isRecording ? 1 : 0.4)
        }
        .frame(minHeight: 28)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isRecording ? Color.accentColor.opacity(0.1) : Color.clear)
        )
    }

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
        for window in snapshot.windows where !apps.contains(window.appName) {
            apps.append(window.appName)
        }
        return "Snapshot the windows on screen now, replacing this one: \(apps.joined(separator: ", "))"
    }
}
