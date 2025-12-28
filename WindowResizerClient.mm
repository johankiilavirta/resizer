#import <Cocoa/Cocoa.h>
#import <ApplicationServices/ApplicationServices.h>
#include <iostream>
#include <string>
#include <deque>
#include <vector>
#include <termios.h>
#include <unistd.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <cstring>
#include "WindowResizer.h"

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

    // Check for Ctrl+Cmd modifier combination
    bool ctrl = (flags & kCGEventFlagMaskControl) != 0;
    bool cmd = (flags & kCGEventFlagMaskCommand) != 0;

    if (ctrl && cmd) {
        // Arrow keycodes: Left=123, Right=124, Down=125, Up=126, Enter=36, /=44
        switch (keycode) {
            case 123: // Left arrow
                std::cout << "\n[Ctrl+Cmd+Left] Resizing window to LEFT half..." << std::endl;
                resizeCurrentLeft();
                break;

            case 124: // Right arrow
                std::cout << "\n[Ctrl+Cmd+Right] Resizing window to RIGHT half..." << std::endl;
                resizeCurrentRight();
                break;

            case 126: // Up arrow
                std::cout << "\n[Ctrl+Cmd+Up] Splitting last two windows..." << std::endl;
                splitLastTwoWindows();
                break;

            case 125: // Down arrow
                std::cout << "\n[Ctrl+Cmd+Down] Hiding last resized window(s)..." << std::endl;
                hideLastResizedWindows();
                break;

            case 36: // Enter/Return key
                std::cout << "\n[Ctrl+Cmd+Enter] Resizing window to FULLSCREEN..." << std::endl;
                resizeCurrentFullscreen();
                break;

            case 44: // / key
                std::cout << "\n[Ctrl+Cmd+/] Undoing last resize..." << std::endl;
                undoLastResize();
                break;

            default:
                break;
        }
    }

    return event;
}

// ===============================
// Main Function
// ===============================
int main() {
    @autoreleasepool {
        std::cout << "========================================================" << std::endl;
        std::cout << "Window Resizer Client - Keyboard-Driven Window Manager" << std::endl;
        std::cout << "========================================================" << std::endl;
        std::cout << std::endl;
        std::cout << "Keyboard shortcuts:" << std::endl;
        std::cout << "  Ctrl+Cmd+Left  : Resize current window to LEFT 50%" << std::endl;
        std::cout << "  Ctrl+Cmd+Right : Resize current window to RIGHT 50%" << std::endl;
        std::cout << "  Ctrl+Cmd+Up    : Split last 2 windows side-by-side" << std::endl;
        std::cout << "  Ctrl+Cmd+Down  : Hide last resized window(s)" << std::endl;
        std::cout << "  Ctrl+Cmd+Enter : Resize current window to FULLSCREEN" << std::endl;
        std::cout << "  Ctrl+Cmd+/     : UNDO last resize (restore original position)" << std::endl;
        std::cout << std::endl;
        std::cout << "Make sure Server6 is running on port 12345!" << std::endl;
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
