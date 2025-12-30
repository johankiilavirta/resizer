#import <Cocoa/Cocoa.h>
#import <ApplicationServices/ApplicationServices.h>
#include <iostream>
#include <string>
#include <deque>
#include <vector>
#include <map>
#include <fstream>
#include <sstream>
#include <termios.h>
#include <unistd.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <cstring>
#include <pwd.h>
#include <fcntl.h>
#include <dispatch/dispatch.h>
#include "WindowResizer.h"

// Global config path for file watcher
std::string g_configPath;

// ===============================
// Keybinding Configuration
// ===============================
struct KeybindingConfig {
    int keycode;
    CGEventFlags modifiers;
};

std::map<std::string, KeybindingConfig> keybindings;

// Default keybindings
void loadDefaultKeybindings() {
    keybindings["resizeLeft"] = {123, kCGEventFlagMaskControl | kCGEventFlagMaskCommand};   // Left arrow
    keybindings["resizeRight"] = {124, kCGEventFlagMaskControl | kCGEventFlagMaskCommand};  // Right arrow
    keybindings["split"] = {126, kCGEventFlagMaskControl | kCGEventFlagMaskCommand};        // Up arrow
    keybindings["hide"] = {125, kCGEventFlagMaskControl | kCGEventFlagMaskCommand};         // Down arrow
    keybindings["fullscreen"] = {36, kCGEventFlagMaskControl | kCGEventFlagMaskCommand};    // Enter
    keybindings["undo"] = {44, kCGEventFlagMaskControl | kCGEventFlagMaskCommand};          // /
}

// Parse modifiers from JSON array
CGEventFlags parseModifiers(const std::string& modifiersStr) {
    CGEventFlags flags = 0;
    if (modifiersStr.find("control") != std::string::npos) {
        flags |= kCGEventFlagMaskControl;
    }
    if (modifiersStr.find("command") != std::string::npos) {
        flags |= kCGEventFlagMaskCommand;
    }
    if (modifiersStr.find("option") != std::string::npos) {
        flags |= kCGEventFlagMaskAlternate;
    }
    if (modifiersStr.find("shift") != std::string::npos) {
        flags |= kCGEventFlagMaskShift;
    }
    return flags;
}

// Simple JSON parsing for keybinding config
void parseKeybindingFromJSON(const std::string& json, const std::string& actionName) {
    // Find the action block
    std::string searchFor = "\"" + actionName + "\"";
    size_t pos = json.find(searchFor);
    if (pos == std::string::npos) return;

    // Find keycode
    size_t keycodePos = json.find("\"keycode\"", pos);
    if (keycodePos == std::string::npos || keycodePos > pos + 200) return;

    size_t colonPos = json.find(":", keycodePos);
    if (colonPos == std::string::npos) return;

    size_t numStart = json.find_first_of("0123456789", colonPos);
    if (numStart == std::string::npos) return;

    size_t numEnd = json.find_first_not_of("0123456789", numStart);
    if (numEnd == std::string::npos) numEnd = json.length();

    int keycode = std::stoi(json.substr(numStart, numEnd - numStart));

    // Find modifiers array
    size_t modPos = json.find("\"modifiers\"", pos);
    if (modPos == std::string::npos || modPos > pos + 200) return;

    size_t arrayStart = json.find("[", modPos);
    size_t arrayEnd = json.find("]", arrayStart);
    if (arrayStart == std::string::npos || arrayEnd == std::string::npos) return;

    std::string modifiersStr = json.substr(arrayStart, arrayEnd - arrayStart + 1);
    CGEventFlags modifiers = parseModifiers(modifiersStr);

    keybindings[actionName] = {keycode, modifiers};
}

// Load keybindings from config file
void loadKeybindingsFromConfig(bool isReload = false) {
    loadDefaultKeybindings();

    // Get home directory
    const char* homeDir = getenv("HOME");
    if (!homeDir) {
        struct passwd* pw = getpwuid(getuid());
        if (pw) homeDir = pw->pw_dir;
    }
    if (!homeDir) {
        std::cout << "Using default keybindings (could not find home directory)" << std::endl;
        return;
    }

    g_configPath = std::string(homeDir) + "/.config/windowresizer/config.json";
    std::ifstream file(g_configPath);

    if (!file.is_open()) {
        if (!isReload) {
            std::cout << "Using default keybindings (no config file at " << g_configPath << ")" << std::endl;
        }
        return;
    }

    std::stringstream buffer;
    buffer << file.rdbuf();
    std::string json = buffer.str();
    file.close();

    // Parse each action
    parseKeybindingFromJSON(json, "resizeLeft");
    parseKeybindingFromJSON(json, "resizeRight");
    parseKeybindingFromJSON(json, "split");
    parseKeybindingFromJSON(json, "hide");
    parseKeybindingFromJSON(json, "fullscreen");
    parseKeybindingFromJSON(json, "undo");

    if (isReload) {
        std::cout << "\n[Config] Reloaded keybindings from " << g_configPath << std::endl;
    } else {
        std::cout << "Loaded keybindings from " << g_configPath << std::endl;
    }
}

// ===============================
// File Watcher for Config Changes
// ===============================
dispatch_source_t g_configWatcher = nullptr;

void setupConfigFileWatcher() {
    if (g_configPath.empty()) return;

    // Open the config file (or directory) for monitoring
    int fd = open(g_configPath.c_str(), O_EVTONLY);
    if (fd < 0) {
        // Config file doesn't exist yet, watch the directory instead
        std::string configDir = g_configPath.substr(0, g_configPath.rfind('/'));
        fd = open(configDir.c_str(), O_EVTONLY);
        if (fd < 0) {
            std::cerr << "Could not set up config file watcher" << std::endl;
            return;
        }
    }

    // Create dispatch source for file changes
    dispatch_queue_t queue = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0);
    g_configWatcher = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, fd,
        DISPATCH_VNODE_WRITE | DISPATCH_VNODE_DELETE | DISPATCH_VNODE_RENAME | DISPATCH_VNODE_EXTEND,
        queue);

    if (!g_configWatcher) {
        close(fd);
        std::cerr << "Could not create config file watcher" << std::endl;
        return;
    }

    // Set up event handler
    dispatch_source_set_event_handler(g_configWatcher, ^{
        // Small delay to ensure file is fully written
        usleep(100000); // 100ms
        loadKeybindingsFromConfig(true);
    });

    // Clean up on cancel
    dispatch_source_set_cancel_handler(g_configWatcher, ^{
        close(fd);
    });

    dispatch_resume(g_configWatcher);
    std::cout << "Watching config file for changes..." << std::endl;
}

// Check if a key event matches a keybinding
bool matchesKeybinding(int keycode, CGEventFlags flags, const std::string& action) {
    auto it = keybindings.find(action);
    if (it == keybindings.end()) return false;

    const auto& binding = it->second;
    if (keycode != binding.keycode) return false;

    // Check required modifiers are present
    CGEventFlags required = binding.modifiers;
    CGEventFlags mask = kCGEventFlagMaskControl | kCGEventFlagMaskCommand |
                        kCGEventFlagMaskAlternate | kCGEventFlagMaskShift;

    return (flags & mask) == required;
}

// ===============================
// Window History for Split Screen
// ===============================
struct WindowInfo {
    pid_t pid;
    std::string appName;
    std::string windowTitle;
    uint32_t windowID;
};

class WindowHistory {
private:
    std::deque<WindowInfo> history;
    const size_t maxSize = 10;

public:
    void addWindow(const WindowInfo& info) {
        // Don't add duplicate consecutive entries
        if (!history.empty() && history.front().pid == info.pid &&
            history.front().windowID == info.windowID) {
            return;
        }
        history.push_front(info);
        if (history.size() > maxSize) {
            history.pop_back();
        }
    }

    std::vector<WindowInfo> getLastTwo() {
        std::vector<WindowInfo> result;
        for (size_t i = 0; i < std::min((size_t)2, history.size()); i++) {
            result.push_back(history[i]);
        }
        return result;
    }

    size_t size() const { return history.size(); }
};

// Global window history
WindowHistory windowHistory;

// Undo history - stores window states before each resize operation
std::deque<std::vector<WindowState>> undoHistory;
const size_t maxUndoHistory = 20;

// Track last resized windows (for hide feature)
std::vector<WindowInfo> lastResizedWindows;

// ===============================
// Terminal Settings for Raw Mode
// ===============================
static struct termios originalTerm;

void setRawTerminal() {
    tcgetattr(STDIN_FILENO, &originalTerm);
    struct termios term = originalTerm;
    term.c_lflag &= ~ECHO;
    term.c_lflag &= ~ICANON;
    tcsetattr(STDIN_FILENO, TCSANOW, &term);
}

void resetTerminal() {
    tcsetattr(STDIN_FILENO, TCSANOW, &originalTerm);
}

// ===============================
// JSON Parsing Helpers
// ===============================
pid_t parsePID(const std::string& json) {
    size_t pos = json.find("\"pid\"");
    if (pos == std::string::npos) return 0;

    size_t colon = json.find(":", pos);
    if (colon == std::string::npos) return 0;

    size_t start = json.find_first_of("0123456789", colon);
    if (start == std::string::npos) return 0;

    size_t end = json.find_first_not_of("0123456789", start);
    if (end == std::string::npos) end = json.length();

    return std::stoi(json.substr(start, end - start));
}

std::string parseStringField(const std::string& json, const std::string& field) {
    std::string searchFor = "\"" + field + "\"";
    size_t pos = json.find(searchFor);
    if (pos == std::string::npos) return "";

    size_t colon = json.find(":", pos);
    if (colon == std::string::npos) return "";

    size_t quote1 = json.find("\"", colon);
    if (quote1 == std::string::npos) return "";

    size_t quote2 = json.find("\"", quote1 + 1);
    if (quote2 == std::string::npos) return "";

    return json.substr(quote1 + 1, quote2 - quote1 - 1);
}

uint32_t parseWindowID(const std::string& json) {
    size_t pos = json.find("\"windowID\"");
    if (pos == std::string::npos) return 0;

    size_t colon = json.find(":", pos);
    if (colon == std::string::npos) return 0;

    size_t start = json.find_first_of("0123456789", colon);
    if (start == std::string::npos) return 0;

    size_t end = json.find_first_not_of("0123456789", start);
    if (end == std::string::npos) end = json.length();

    return std::stoul(json.substr(start, end - start));
}

// ===============================
// TCP Client Function
// ===============================
std::string queryServer() {
    const char* SERVER_IP = "127.0.0.1";
    const int SERVER_PORT = 12345;

    int clientSocket = socket(AF_INET, SOCK_STREAM, 0);
    if (clientSocket == -1) {
        std::cerr << "Error creating socket" << std::endl;
        return "";
    }

    sockaddr_in serverAddr{};
    serverAddr.sin_family = AF_INET;
    serverAddr.sin_port = htons(SERVER_PORT);
    if (inet_pton(AF_INET, SERVER_IP, &serverAddr.sin_addr) <= 0) {
        std::cerr << "Invalid address" << std::endl;
        close(clientSocket);
        return "";
    }

    if (connect(clientSocket, (struct sockaddr*)&serverAddr, sizeof(serverAddr)) == -1) {
        std::cerr << "Connection failed - is Server6 running?" << std::endl;
        close(clientSocket);
        return "";
    }

    char buffer[2048] = {0};
    ssize_t bytesReceived = recv(clientSocket, buffer, sizeof(buffer) - 1, 0);
    close(clientSocket);

    if (bytesReceived <= 0) {
        std::cerr << "Error receiving data from server" << std::endl;
        return "";
    }

    buffer[bytesReceived] = '\0';
    return std::string(buffer);
}

// Query server and update window history
WindowInfo queryServerAndUpdateHistory() {
    std::string response = queryServer();
    WindowInfo info = {0, "", "", 0};

    if (response.empty()) {
        return info;
    }

    info.pid = parsePID(response);
    info.appName = parseStringField(response, "appName");
    info.windowTitle = parseStringField(response, "windowTitle");
    info.windowID = parseWindowID(response);

    if (info.pid > 0) {
        windowHistory.addWindow(info);
        std::cout << "Current window: " << info.appName << " - " << info.windowTitle
                  << " (PID: " << info.pid << ")" << std::endl;
    }

    return info;
}

// ===============================
// Window Resizing Actions
// ===============================
// Helper to save window state before resizing
void saveStateForUndo(const std::vector<WindowInfo>& windows) {
    std::vector<WindowState> states;
    for (const auto& win : windows) {
        WindowState state;
        if (getWindowState(win.pid, win.windowTitle, state)) {
            states.push_back(state);
        }
    }
    if (!states.empty()) {
        undoHistory.push_front(states);
        if (undoHistory.size() > maxUndoHistory) {
            undoHistory.pop_back();
        }
    }
}

void resizeCurrentLeft() {
    WindowInfo info = queryServerAndUpdateHistory();
    if (info.pid > 0) {
        // Save state for undo
        saveStateForUndo({info});
        lastResizedWindows = {info};

        resizeWindowLeft(info.pid, info.windowTitle);
    }
}

void resizeCurrentRight() {
    WindowInfo info = queryServerAndUpdateHistory();
    if (info.pid > 0) {
        // Save state for undo
        saveStateForUndo({info});
        lastResizedWindows = {info};

        resizeWindowRight(info.pid, info.windowTitle);
    }
}

void resizeCurrentFullscreen() {
    WindowInfo info = queryServerAndUpdateHistory();
    if (info.pid > 0) {
        // Save state for undo
        saveStateForUndo({info});
        lastResizedWindows = {info};

        resizeWindowFullscreen(info.pid, info.windowTitle);
    }
}

void splitLastTwoWindows() {
    // First update history with current window
    queryServerAndUpdateHistory();

    auto windows = windowHistory.getLastTwo();

    // If only 1 window known, resize it to fullscreen instead
    if (windows.size() < 2) {
        std::cout << "Only 1 window known - resizing to fullscreen instead" << std::endl;
        resizeCurrentFullscreen();  // Reuse the working fullscreen logic
        return;
    }

    std::cout << "Splitting: " << windows[0].appName << " - " << windows[0].windowTitle
              << " (left) and " << windows[1].appName << " - " << windows[1].windowTitle
              << " (right)" << std::endl;

    // Save states for undo (both windows)
    saveStateForUndo(windows);
    lastResizedWindows = windows;

    // Current window -> left, Previous window -> right (with titles for matching)
    resizeWindowLeft(windows[0].pid, windows[0].windowTitle);
    resizeWindowRight(windows[1].pid, windows[1].windowTitle);
}

void hideLastResizedWindows() {
    std::vector<WindowInfo> windowsToHide = lastResizedWindows;

    // If no windows have been resized yet, hide the current focused window
    if (windowsToHide.empty()) {
        WindowInfo info = queryServerAndUpdateHistory();
        if (info.pid <= 0) {
            std::cerr << "No window to hide" << std::endl;
            return;
        }
        windowsToHide = {info};
    }

    // Save current state BEFORE hiding (so undo can restore position + unminimize)
    saveStateForUndo(windowsToHide);
    lastResizedWindows = windowsToHide;

    std::cout << "Hiding " << windowsToHide.size() << " window(s)..." << std::endl;
    for (const auto& win : windowsToHide) {
        hideWindow(win.pid, win.windowTitle);
    }
}

void undoLastResize() {
    if (undoHistory.empty()) {
        std::cerr << "Nothing to undo" << std::endl;
        return;
    }

    // Get the states we're about to restore TO
    auto statesToRestore = undoHistory.front();
    undoHistory.pop_front();

    // Save CURRENT state of those windows BEFORE restoring (so undo can be undone)
    std::vector<WindowState> currentStates;
    for (const auto& state : statesToRestore) {
        WindowState current;
        if (getWindowState(state.pid, state.windowTitle, current)) {
            currentStates.push_back(current);
        }
    }

    // Push current states to undo history (so next undo reverses this undo)
    if (!currentStates.empty()) {
        undoHistory.push_front(currentStates);
    }

    // Now restore to the saved states
    std::cout << "Undoing (press Ctrl+Cmd+/ again to redo)..." << std::endl;
    for (const auto& state : statesToRestore) {
        restoreWindow(state);
    }
}

// ===============================
// Keyboard Event Callback
// ===============================
CGEventRef eventCallback(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *refcon) {
    // Handle event tap being disabled
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        CGEventTapEnable((CFMachPortRef)refcon, true);
        return event;
    }

    if (type != kCGEventKeyDown) {
        return event;
    }

    CGEventFlags flags = CGEventGetFlags(event);
    int keycode = (int)CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);

    // Check configurable keybindings
    if (matchesKeybinding(keycode, flags, "resizeLeft")) {
        std::cout << "\n[Resize Left] Resizing window to LEFT half..." << std::endl;
        resizeCurrentLeft();
    }
    else if (matchesKeybinding(keycode, flags, "resizeRight")) {
        std::cout << "\n[Resize Right] Resizing window to RIGHT half..." << std::endl;
        resizeCurrentRight();
    }
    else if (matchesKeybinding(keycode, flags, "split")) {
        std::cout << "\n[Split] Splitting last two windows..." << std::endl;
        splitLastTwoWindows();
    }
    else if (matchesKeybinding(keycode, flags, "hide")) {
        std::cout << "\n[Hide] Hiding last resized window(s)..." << std::endl;
        hideLastResizedWindows();
    }
    else if (matchesKeybinding(keycode, flags, "fullscreen")) {
        std::cout << "\n[Fullscreen] Resizing window to FULLSCREEN..." << std::endl;
        resizeCurrentFullscreen();
    }
    else if (matchesKeybinding(keycode, flags, "undo")) {
        std::cout << "\n[Undo] Undoing last resize..." << std::endl;
        undoLastResize();
    }

    return event;
}

// Helper to format keybinding for display
std::string formatKeybinding(const std::string& action) {
    auto it = keybindings.find(action);
    if (it == keybindings.end()) return "Not set";

    const auto& binding = it->second;
    std::string result;

    if (binding.modifiers & kCGEventFlagMaskControl) result += "Ctrl+";
    if (binding.modifiers & kCGEventFlagMaskCommand) result += "Cmd+";
    if (binding.modifiers & kCGEventFlagMaskAlternate) result += "Opt+";
    if (binding.modifiers & kCGEventFlagMaskShift) result += "Shift+";

    // Key name
    switch (binding.keycode) {
        case 123: result += "Left"; break;
        case 124: result += "Right"; break;
        case 125: result += "Down"; break;
        case 126: result += "Up"; break;
        case 36: result += "Enter"; break;
        case 44: result += "/"; break;
        case 49: result += "Space"; break;
        default: result += "Key" + std::to_string(binding.keycode); break;
    }

    return result;
}

// ===============================
// Main Function
// ===============================
int main() {
    @autoreleasepool {
        // Load keybindings from config file
        loadKeybindingsFromConfig();

        // Set up file watcher for live config reloading
        setupConfigFileWatcher();

        std::cout << "========================================================" << std::endl;
        std::cout << "Window Resizer Client - Keyboard-Driven Window Manager" << std::endl;
        std::cout << "========================================================" << std::endl;
        std::cout << std::endl;
        std::cout << "Keyboard shortcuts:" << std::endl;
        std::cout << "  " << formatKeybinding("resizeLeft") << " : Resize current window to LEFT 50%" << std::endl;
        std::cout << "  " << formatKeybinding("resizeRight") << " : Resize current window to RIGHT 50%" << std::endl;
        std::cout << "  " << formatKeybinding("split") << " : Split last 2 windows side-by-side" << std::endl;
        std::cout << "  " << formatKeybinding("hide") << " : Hide last resized window(s)" << std::endl;
        std::cout << "  " << formatKeybinding("fullscreen") << " : Resize current window to FULLSCREEN" << std::endl;
        std::cout << "  " << formatKeybinding("undo") << " : UNDO last resize (restore original position)" << std::endl;
        std::cout << std::endl;
        std::cout << "Config: ~/.config/windowresizer/config.json" << std::endl;
        std::cout << "Make sure FocusAppListener is running on port 12345!" << std::endl;
        std::cout << "Press Ctrl+C to quit." << std::endl;
        std::cout << "========================================================" << std::endl;
        std::cout << std::endl;

        setRawTerminal();
        atexit(resetTerminal);

        // Set up global event tap for keyboard events
        CFMachPortRef eventTap = CGEventTapCreate(
            kCGSessionEventTap,
            kCGHeadInsertEventTap,
            kCGEventTapOptionDefault,
            CGEventMaskBit(kCGEventKeyDown),
            eventCallback,
            nullptr
        );

        if (!eventTap) {
            std::cerr << "ERROR: Failed to create event tap!" << std::endl;
            std::cerr << "Make sure Accessibility permissions are granted in System Preferences." << std::endl;
            std::cerr << "Go to: System Preferences > Security & Privacy > Privacy > Accessibility" << std::endl;
            return 1;
        }

        // Pass eventTap to callback for re-enabling if disabled
        CGEventTapEnable(eventTap, true);

        CFRunLoopSourceRef runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, eventTap, 0);
        CFRunLoopAddSource(CFRunLoopGetCurrent(), runLoopSource, kCFRunLoopCommonModes);

        std::cout << "Listening for keyboard shortcuts..." << std::endl;
        std::cout << std::endl;

        // Run the event loop
        CFRunLoopRun();

        CFRelease(runLoopSource);
        CFRelease(eventTap);
    }

    return 0;
}
