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

            windowPickerRow
            windowPickerStyleRow

            Divider()
                .opacity(0.5)

            // Footer with reset button
            footerView
        }
        .frame(width: 340, height: 510)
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

            Text("Window Resizer")
                .font(.system(size: 15, weight: .semibold))

            Spacer()

            Text("Keybindings")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var windowPickerRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "rectangle.stack")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text("Window Picker")
                    .font(.system(size: 13, weight: .medium))
                Text(configManager.windowPickerStyle == "list"
                     ? "Press \(configManager.windowPickerShortcut), then 1–9"
                     : "Press \(configManager.windowPickerShortcut), arrows, then ↩")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Toggle("", isOn: Binding(
                get: { configManager.windowPickerEnabled },
                set: { configManager.windowPickerEnabled = $0 }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }

    private var windowPickerStyleRow: some View {
        HStack(spacing: 12) {
            Picker("", selection: Binding(
                get: { configManager.windowPickerStyle },
                set: { configManager.windowPickerStyle = $0 }
            )) {
                Text("Carousel").tag("carousel")
                Text("List").tag("list")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 140)

            Toggle("Previews", isOn: Binding(
                get: { configManager.windowPickerPreviews },
                set: { configManager.windowPickerPreviews = $0 }
            ))
            .toggleStyle(.checkbox)
            .font(.system(size: 11))
            .disabled(configManager.windowPickerStyle == "list")
            .help("Show what each window looks like. Needs Screen Recording permission.")

            Spacer()
        }
        .controlSize(.small)
        .disabled(!configManager.windowPickerEnabled)
        .padding(.leading, 52)
        .padding(.trailing, 16)
        .padding(.bottom, 10)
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

            Text("Click to change")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)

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

    private var binding: Binding<Keybinding> {
        Binding(
            get: { configManager.binding(for: action) },
            set: { configManager.setBinding($0, for: action) }
        )
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: action.icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24)

            Text(action.displayName)
                .font(.system(size: 13, weight: .medium))

            Spacer()

            KeybindingButton(
                keybinding: binding,
                isRecording: $isRecording,
                conflict: { configManager.action(using: $0, otherThan: action)?.displayName }
            )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isRecording ? Color.accentColor.opacity(0.1) : Color.clear)
        )
        .contentShape(Rectangle())
    }
}

// MARK: - Preview

struct KeybindingSettingsView_Previews: PreviewProvider {
    static var previews: some View {
        KeybindingSettingsView()
            .preferredColorScheme(.dark)
    }
}
