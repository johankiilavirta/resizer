import Combine
import Foundation

final class KeybindingConfigManager: ObservableObject {
    static let shared = KeybindingConfigManager()
    static let configDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/windowresizer")

    @Published var config: KeybindingConfigData {
        didSet {
            if !reloadingFromDisk { save() }
            WindowResizerService.shared.applyConfig(config)
        }
    }

    private let configFile = configDirectory.appendingPathComponent("config.json")
    private var reloadingFromDisk = false

    private init() {
        config = KeybindingConfigData.decode(from: try? Data(contentsOf: configFile))
    }

    func reloadFromDisk() {
        let loaded = KeybindingConfigData.decode(from: try? Data(contentsOf: configFile))
        guard loaded != config else { return }
        reloadingFromDisk = true
        config = loaded
        reloadingFromDisk = false
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: Self.configDirectory, withIntermediateDirectories: true)
        try? encoder.encode(config).write(to: configFile, options: .atomic)
    }

    func resetToDefaults() {
        var defaults = KeybindingConfigData.defaults
        defaults.snapshot = config.snapshot
        config = defaults
    }

    func takeSnapshot() -> Bool {
        guard let windows = WindowResizerService.shared.captureCurrentSnapshot(), !windows.isEmpty else {
            return false
        }
        config.snapshot = windows
        return true
    }
}
