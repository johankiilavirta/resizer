import SwiftUI
import AppKit

// One app: the menu bar settings panel (SwiftUI) and the shortcut handling
// (WindowResizerUnified.mm, started through WindowResizerService.h).

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        WindowResizerServiceStart()
    }
}

@main
struct WindowResizerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var configManager = KeybindingConfigManager.shared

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
