import SwiftUI
import AppKit

@main
struct WindowResizerSettingsApp: App {
    @StateObject private var configManager = KeybindingConfigManager.shared

    init() {
        // Launch the background service with a small delay to ensure system is ready
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            WindowResizerSettingsApp.ensureServiceRunning()
        }

        // Relaunch the service if it crashes. (It no longer quits on its own when
        // Accessibility permission is missing, so this can't cause an alert loop.)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) {
            Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { _ in
                WindowResizerSettingsApp.ensureServiceRunning()
            }
        }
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

    private static func isServiceRunning() -> Bool {
        let runningApps = NSWorkspace.shared.runningApplications
        return runningApps.contains { $0.bundleIdentifier == "com.windowresizer.app" }
    }

    private static func getServicePath() -> String? {
        let settingsPath = Bundle.main.bundlePath
        let parentDir = (settingsPath as NSString).deletingLastPathComponent
        let servicePath = (parentDir as NSString).appendingPathComponent("WindowResizer.app")

        if FileManager.default.fileExists(atPath: servicePath) {
            return servicePath
        }
        return nil
    }

    static func ensureServiceRunning() {
        guard !isServiceRunning() else {
            return
        }

        guard let servicePath = getServicePath() else {
            print("WindowResizer.app not found")
            return
        }

        print("Starting WindowResizer background service...")
        launchService(at: servicePath, retryCount: 3)
    }

    private static func launchService(at path: String, retryCount: Int) {
        let url = URL(fileURLWithPath: path)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false

        NSWorkspace.shared.openApplication(at: url, configuration: config) { app, error in
            if let error = error {
                print("Failed to launch WindowResizer: \(error)")
                if retryCount > 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                        launchService(at: path, retryCount: retryCount - 1)
                    }
                }
            } else if app != nil {
                print("WindowResizer background service started successfully")
            }
        }
    }
}
