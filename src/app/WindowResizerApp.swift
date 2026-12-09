import SwiftUI
import AppKit

final class KeybindingConfigManager: ObservableObject {
    static let shared = KeybindingConfigManager()

    @Published var config: KeybindingConfigData {
        didSet { save() }
    }

    private let configFile = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/windowresizer/config.json")

    init() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        config = (try? Data(contentsOf: configFile))
            .flatMap { try? decoder.decode(KeybindingConfigData.self, from: $0) }
            ?? .defaults
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try? FileManager.default.createDirectory(at: configFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoder.encode(config).write(to: configFile, options: .atomic)
    }

    func resetToDefaults() {
        var defaults = KeybindingConfigData.defaults
        defaults.snapshots = config.snapshots
        config = defaults
    }

    var snapshot: Snapshot? { config.snapshots?.first }

    func takeSnapshot() -> Bool {
        guard let json = WindowResizerServiceCaptureSnapshot() else { return false }
        defer { free(json) }
        guard let windows = try? JSONDecoder().decode([SnapshotWindow].self, from: Data(String(cString: json).utf8)),
              !windows.isEmpty else {
            return false
        }
        config.snapshots = [Snapshot(name: "Snapshot 1", takenAt: Date(), windows: windows)]
        return true
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        WindowResizerServiceStart()
    }
}

struct WindowResizerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            KeybindingSettingsView()
        } label: {
            Image(systemName: "rectangle.split.2x1")
                .symbolRenderingMode(.hierarchical)
        }
        .menuBarExtraStyle(.window)
    }
}
