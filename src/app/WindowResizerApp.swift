import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        DragSnapSettings.appDidLaunch()
        WindowResizerService.shared.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        DragSnapSettings.appWillQuit()
    }
}

struct WindowResizerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    private static let menuBarImage: NSImage = {
        if let img = Bundle.main.image(forResource: "MenuBarIcon") {
            img.isTemplate = true
            img.size = NSSize(width: 20, height: 16)
            return img
        }
        let fallback = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: "WindowResizer")!
        fallback.isTemplate = true
        return fallback
    }()

    var body: some Scene {
        MenuBarExtra {
            KeybindingSettingsView()
        } label: {
            Image(nsImage: Self.menuBarImage)
        }
        .menuBarExtraStyle(.window)
    }
}
