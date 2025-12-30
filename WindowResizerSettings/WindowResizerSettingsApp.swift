import SwiftUI

@main
struct WindowResizerSettingsApp: App {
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
