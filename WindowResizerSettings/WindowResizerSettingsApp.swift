import SwiftUI
import AppKit

@main
struct WindowResizerSettingsApp: App {
    @StateObject private var configManager = KeybindingConfigManager.shared

    init() {
        // Launch the background service (WindowResizer.app)
        launchBackgroundService()
    }

    var body: some Scene {
        MenuBarExtra {
            KeybindingSettingsView()
        } label: {
            Image(systemName: "rectangle.split.2x1")
                .symbolRenderingMode(.hierarchical)
        }
        .menuBarExtraStyle(.window)
    }

    private func launchBackgroundService() {
        // Find WindowResizer.app in the same directory
        let settingsPath = Bundle.main.bundlePath
        let parentDir = (settingsPath as NSString).deletingLastPathComponent
        let servicePath = (parentDir as NSString).appendingPathComponent("WindowResizer.app")

        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: servicePath) {
            let url = URL(fileURLWithPath: servicePath)
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false  // Don't bring to front
            NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
                if let error = error {
                    print("Failed to launch WindowResizer: \(error)")
                }
            }
        }
    }
}
