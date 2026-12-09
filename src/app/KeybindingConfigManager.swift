import Combine
import Foundation

final class KeybindingConfigManager: ObservableObject {
    static let shared = KeybindingConfigManager()

    @Published var config: KeybindingConfigData {
        didSet { save() }
    }

    private let configFile = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/windowresizer/config.json")

    private init() {
        config = (try? Data(contentsOf: configFile))
            .flatMap { try? JSONDecoder().decode(KeybindingConfigData.self, from: $0) }
            ?? .defaults
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: configFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoder.encode(config).write(to: configFile, options: .atomic)
    }

    func resetToDefaults() {
        var defaults = KeybindingConfigData.defaults
        defaults.snapshot = config.snapshot
        config = defaults
    }

    func takeSnapshot() -> Bool {
        guard let json = WindowResizerServiceCaptureSnapshot() else { return false }
        defer { free(json) }
        guard let windows = try? JSONDecoder().decode([SnapshotWindow].self, from: Data(String(cString: json).utf8)),
              !windows.isEmpty else {
            return false
        }
        config.snapshot = windows
        return true
    }
}
