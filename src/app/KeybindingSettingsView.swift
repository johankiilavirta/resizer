import SwiftUI
import AppKit
import ApplicationServices

enum AppAppearance: String {
    case system, light, dark

    var next: AppAppearance {
        switch self {
        case .system: return .light
        case .light: return .dark
        case .dark: return .system
        }
    }

    var icon: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }

    var label: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

private struct WindowAppearanceBinder: NSViewRepresentable {
    let appearance: NSAppearance?

    func makeNSView(context: Context) -> AppearanceView {
        let view = AppearanceView()
        view.targetAppearance = appearance
        return view
    }

    func updateNSView(_ nsView: AppearanceView, context: Context) {
        nsView.targetAppearance = appearance
        nsView.apply()
    }

    final class AppearanceView: NSView {
        var targetAppearance: NSAppearance?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        func apply() {
            window?.appearance = targetAppearance
        }
    }
}

struct KeybindingSettingsView: View {
    @ObservedObject private var configManager = KeybindingConfigManager.shared
    @AppStorage("appAppearance") private var appearance: AppAppearance = .system
    @State private var showingResetConfirmation = false
    @State private var accessibilityTrusted = AXIsProcessTrusted()
    @State private var dragSnapEnabled = DragSnapSettings.isEnabled

    var body: some View {
        VStack(spacing: 0) {
            headerView
            divider
            if !accessibilityTrusted {
                accessibilityBanner
                divider
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(KeybindingAction.groups, id: \.title) { group in
                    Text(group.title.uppercased())
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.8)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                        .padding(.top, 10)
                        .padding(.bottom, 2)
                    ForEach(group.actions, id: \.self) { action in
                        KeybindingRow(action: action, configManager: configManager)
                    }
                }
            }
            .padding(.bottom, 10)
        }
        .frame(width: 340)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .preferredColorScheme(appearance.colorScheme)
        .background(WindowAppearanceBinder(appearance: appearance.nsAppearance))
        .onAppear {
            accessibilityTrusted = AXIsProcessTrusted()
            if #available(macOS 15.0, *) {
                dragSnapEnabled = DragSnapSettings.isEnabled
            }
        }
        .task(id: accessibilityTrusted) {
            while !accessibilityTrusted && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                accessibilityTrusted = AXIsProcessTrusted()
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

    private var divider: some View {
        Divider().opacity(0.5)
    }

    private var headerView: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 22, height: 22)

            Text("WindowResizer")
                .font(.system(size: 15, weight: .semibold))

            Spacer()

            HStack(spacing: 2) {
                Button {
                    dragSnapEnabled.toggle()
                    DragSnapSettings.setEnabled(dragSnapEnabled)
                } label: {
                    ZStack {
                        Image(systemName: "macwindow")
                            .font(.system(size: 12, weight: .medium))
                        if !dragSnapEnabled {
                            Capsule()
                                .frame(width: 17, height: 1.4)
                                .rotationEffect(.degrees(45))
                        }
                    }
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Snap windows by dragging")
                .accessibilityValue(dragSnapEnabled ? "On" : "Off")
                .help(dragSnapEnabled
                      ? "Drag to a side for half, a corner for a quarter, or the top to fill. Hold Option to move freely. Click to restore macOS tiling and switching Spaces at screen edges."
                      : "Turn on drag snapping. This replaces macOS tiling and stops windows held at a screen edge from switching Spaces while WindowResizer is running.")

                Button { appearance = appearance.next } label: {
                    Image(systemName: appearance.icon)
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Appearance: \(appearance.label) (click for \(appearance.next.label))")

                Button { showingResetConfirmation = true } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Reset all keybindings to defaults")

                Button { NSApp.terminate(nil) } label: {
                    Image(systemName: "power")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Quit WindowResizer (⌘Q)")
                .keyboardShortcut("q")
            }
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
                    .foregroundStyle(isEnabled ? .primary : .tertiary)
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
        .frame(minHeight: 24)
        .padding(.horizontal, 16)
        .padding(.vertical, 3)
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
        guard let snapshot = configManager.config.snapshot else {
            return "Snapshot the windows on screen now"
        }
        var apps: [String] = []
        for window in snapshot where !apps.contains(window.appName) {
            apps.append(window.appName)
        }
        return "Snapshot the windows on screen now, replacing this one: \(apps.joined(separator: ", "))"
    }
}
