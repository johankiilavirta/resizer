// WindowResizerUnified.mm - Single unified app combining server + client + menu bar
#import <Cocoa/Cocoa.h>
#import <ApplicationServices/ApplicationServices.h>
#include <iostream>
#include <string>
#include <deque>
#include <vector>
#include <map>
#include <set>
#include <fstream>
#include <sstream>
#include <pwd.h>
#include <fcntl.h>
#include <dispatch/dispatch.h>
#include <atomic>
#include "WindowResizer.h"

// ===============================
// Global State (replaces TCP server)
// ===============================
@interface FocusTracker : NSObject
@property (nonatomic, assign) pid_t currentPID;
@property (nonatomic, strong) NSString *currentAppName;
@property (nonatomic, strong) NSString *currentWindowTitle;
@property (nonatomic, assign) CGWindowID currentWindowID;
@end

@implementation FocusTracker
@end

FocusTracker *g_focusTracker = nil;
AXObserverRef g_currentObserver = NULL;
pid_t g_currentObservedPID = 0;

// ===============================
// Keybinding Configuration
// ===============================
std::string g_configPath;

struct KeybindingConfig {
    int keycode;
    CGEventFlags modifiers;
};

std::map<std::string, KeybindingConfig> keybindings;

void loadDefaultKeybindings() {
    keybindings["resizeLeft"] = {123, kCGEventFlagMaskControl | kCGEventFlagMaskCommand};
    keybindings["resizeRight"] = {124, kCGEventFlagMaskControl | kCGEventFlagMaskCommand};
    keybindings["split"] = {126, kCGEventFlagMaskControl | kCGEventFlagMaskCommand};
    keybindings["hide"] = {125, kCGEventFlagMaskControl | kCGEventFlagMaskCommand};
    keybindings["fullscreen"] = {36, kCGEventFlagMaskControl | kCGEventFlagMaskCommand};
    keybindings["undo"] = {44, kCGEventFlagMaskControl | kCGEventFlagMaskCommand};
}

CGEventFlags parseModifiers(const std::string& modifiersStr) {
    CGEventFlags flags = 0;
    if (modifiersStr.find("control") != std::string::npos) flags |= kCGEventFlagMaskControl;
    if (modifiersStr.find("command") != std::string::npos) flags |= kCGEventFlagMaskCommand;
    if (modifiersStr.find("option") != std::string::npos) flags |= kCGEventFlagMaskAlternate;
    if (modifiersStr.find("shift") != std::string::npos) flags |= kCGEventFlagMaskShift;
    return flags;
}

void parseKeybindingFromJSON(const std::string& json, const std::string& actionName) {
    std::string searchFor = "\"" + actionName + "\"";
    size_t pos = json.find(searchFor);
    if (pos == std::string::npos) return;

    size_t keycodePos = json.find("\"keycode\"", pos);
    if (keycodePos == std::string::npos || keycodePos > pos + 200) return;

    size_t colonPos = json.find(":", keycodePos);
    if (colonPos == std::string::npos) return;

    size_t numStart = json.find_first_of("0123456789", colonPos);
    if (numStart == std::string::npos) return;

    size_t numEnd = json.find_first_not_of("0123456789", numStart);
    if (numEnd == std::string::npos) numEnd = json.length();

    int keycode = std::stoi(json.substr(numStart, numEnd - numStart));

    size_t modPos = json.find("\"modifiers\"", pos);
    if (modPos == std::string::npos || modPos > pos + 200) return;

    size_t arrayStart = json.find("[", modPos);
    size_t arrayEnd = json.find("]", arrayStart);
    if (arrayStart == std::string::npos || arrayEnd == std::string::npos) return;

    std::string modifiersStr = json.substr(arrayStart, arrayEnd - arrayStart + 1);
    CGEventFlags modifiers = parseModifiers(modifiersStr);

    keybindings[actionName] = {keycode, modifiers};
}

void loadKeybindingsFromConfig(bool isReload = false) {
    loadDefaultKeybindings();

    const char* homeDir = getenv("HOME");
    if (!homeDir) {
        struct passwd* pw = getpwuid(getuid());
        if (pw) homeDir = pw->pw_dir;
    }
    if (!homeDir) return;

    g_configPath = std::string(homeDir) + "/.config/windowresizer/config.json";
    std::ifstream file(g_configPath);

    if (!file.is_open()) return;

    std::stringstream buffer;
    buffer << file.rdbuf();
    std::string json = buffer.str();
    file.close();

    parseKeybindingFromJSON(json, "resizeLeft");
    parseKeybindingFromJSON(json, "resizeRight");
    parseKeybindingFromJSON(json, "split");
    parseKeybindingFromJSON(json, "hide");
    parseKeybindingFromJSON(json, "fullscreen");
    parseKeybindingFromJSON(json, "undo");

    if (isReload) {
        NSLog(@"[Config] Reloaded keybindings");
    }
}

// Config file watcher
dispatch_source_t g_configWatcher = nullptr;

void setupConfigFileWatcher() {
    if (g_configPath.empty()) return;

    int fd = open(g_configPath.c_str(), O_EVTONLY);
    if (fd < 0) {
        std::string configDir = g_configPath.substr(0, g_configPath.rfind('/'));
        fd = open(configDir.c_str(), O_EVTONLY);
        if (fd < 0) return;
    }

    dispatch_queue_t queue = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0);
    g_configWatcher = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, fd,
        DISPATCH_VNODE_WRITE | DISPATCH_VNODE_DELETE | DISPATCH_VNODE_RENAME | DISPATCH_VNODE_EXTEND,
        queue);

    if (!g_configWatcher) {
        close(fd);
        return;
    }

    dispatch_source_set_event_handler(g_configWatcher, ^{
        usleep(100000);
        loadKeybindingsFromConfig(true);
    });

    dispatch_source_set_cancel_handler(g_configWatcher, ^{
        close(fd);
    });

    dispatch_resume(g_configWatcher);
}

bool matchesKeybinding(int keycode, CGEventFlags flags, const std::string& action) {
    auto it = keybindings.find(action);
    if (it == keybindings.end()) return false;

    const auto& binding = it->second;
    if (keycode != binding.keycode) return false;

    CGEventFlags required = binding.modifiers;
    CGEventFlags mask = kCGEventFlagMaskControl | kCGEventFlagMaskCommand |
                        kCGEventFlagMaskAlternate | kCGEventFlagMaskShift;

    return (flags & mask) == required;
}

// ===============================
// Window History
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

WindowHistory windowHistory;
std::deque<std::vector<WindowState>> undoHistory;
const size_t maxUndoHistory = 20;
std::vector<WindowInfo> lastResizedWindows;
WindowInfo lastLeftWindow;
WindowInfo lastRightWindow;
WindowInfo lastFullscreenWindow;
bool lastHideWasFullscreen = false;

// ===============================
// Focus Tracking (from FocusAppListener)
// ===============================
void updateWindowInfo(pid_t pid) {
    @autoreleasepool {
        NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
        NSString *appName = app ? app.localizedName : @"Unknown";
        NSString *windowTitle = @"Untitled";
        CGWindowID windowID = 0;

        CFArrayRef windowListRef = CGWindowListCopyWindowInfo(
            kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements,
            kCGNullWindowID
        );

        if (windowListRef) {
            NSArray *windowList = (__bridge NSArray *)windowListRef;
            for (NSDictionary *windowInfo in windowList) {
                NSNumber *windowPID = windowInfo[(id)kCGWindowOwnerPID];
                NSNumber *layer = windowInfo[(id)kCGWindowLayer];

                if ([windowPID intValue] == pid && [layer intValue] == 0) {
                    NSString *title = windowInfo[(id)kCGWindowName];
                    NSNumber *winID = windowInfo[(id)kCGWindowNumber];

                    if (title && title.length > 0) {
                        windowTitle = title;
                    }
                    if (winID) {
                        windowID = [winID unsignedIntValue];
                    }
                    break;
                }
            }
            CFRelease(windowListRef);
        }

        // Update global focus tracker
        g_focusTracker.currentPID = pid;
        g_focusTracker.currentAppName = appName;
        g_focusTracker.currentWindowTitle = windowTitle;
        g_focusTracker.currentWindowID = windowID;

        // Also update history
        WindowInfo info;
        info.pid = pid;
        info.appName = [appName UTF8String];
        info.windowTitle = [windowTitle UTF8String];
        info.windowID = windowID;
        windowHistory.addWindow(info);
    }
}

void windowFocusChanged(AXObserverRef observer, AXUIElementRef element,
                        CFStringRef notification, void *refcon) {
    @autoreleasepool {
        pid_t pid = 0;
        AXUIElementGetPid(element, &pid);
        if (pid > 0) {
            updateWindowInfo(pid);
        }
    }
}

void setupObserverForApp(pid_t pid) {
    if (g_currentObserver != NULL) {
        CFRunLoopRemoveSource(CFRunLoopGetCurrent(),
                             AXObserverGetRunLoopSource(g_currentObserver),
                             kCFRunLoopDefaultMode);
        CFRelease(g_currentObserver);
        g_currentObserver = NULL;
    }

    g_currentObservedPID = pid;

    AXObserverRef observer = NULL;
    AXError error = AXObserverCreate(pid, windowFocusChanged, &observer);
    if (error != kAXErrorSuccess) return;

    AXUIElementRef appElement = AXUIElementCreateApplication(pid);
    error = AXObserverAddNotification(observer, appElement,
                                     kAXFocusedWindowChangedNotification, NULL);

    if (error == kAXErrorSuccess) {
        CFRunLoopAddSource(CFRunLoopGetCurrent(),
                          AXObserverGetRunLoopSource(observer),
                          kCFRunLoopDefaultMode);
        g_currentObserver = observer;
    } else {
        CFRelease(observer);
    }

    CFRelease(appElement);
}

// ===============================
// Window Actions
// ===============================
WindowInfo getCurrentWindow() {
    WindowInfo info;
    info.pid = g_focusTracker.currentPID;
    info.appName = [g_focusTracker.currentAppName UTF8String] ?: "";
    info.windowTitle = [g_focusTracker.currentWindowTitle UTF8String] ?: "";
    info.windowID = g_focusTracker.currentWindowID;
    return info;
}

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
    WindowInfo info = getCurrentWindow();
    if (info.pid > 0) {
        saveStateForUndo({info});
        lastResizedWindows = {info};
        resizeWindowLeft(info.pid, info.windowTitle);
    }
}

void resizeCurrentRight() {
    WindowInfo info = getCurrentWindow();
    if (info.pid > 0) {
        saveStateForUndo({info});
        lastResizedWindows = {info};
        resizeWindowRight(info.pid, info.windowTitle);
    }
}

void resizeCurrentFullscreen() {
    WindowInfo info = getCurrentWindow();
    if (info.pid > 0) {
        saveStateForUndo({info});
        lastResizedWindows = {info};
        resizeWindowFullscreen(info.pid, info.windowTitle);
    }
}

void splitLastTwoWindows() {
    // If last hide was a fullscreen window, restore it to fullscreen
    if (lastHideWasFullscreen && lastFullscreenWindow.pid > 0) {
        @autoreleasepool {
            NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:lastFullscreenWindow.pid];
            if (app && app.isHidden) {
                [app unhide];
                usleep(100000); // 100ms
                saveStateForUndo({lastFullscreenWindow});
                resizeWindowFullscreen(lastFullscreenWindow.pid, lastFullscreenWindow.windowTitle);
                lastHideWasFullscreen = false;
                return;
            }
        }
    }

    // If we have saved left/right windows and any are hidden, restore them
    if (lastLeftWindow.pid > 0 && lastRightWindow.pid > 0) {
        @autoreleasepool {
            NSRunningApplication *leftApp = [NSRunningApplication runningApplicationWithProcessIdentifier:lastLeftWindow.pid];
            NSRunningApplication *rightApp = [NSRunningApplication runningApplicationWithProcessIdentifier:lastRightWindow.pid];

            bool leftHidden = leftApp && leftApp.isHidden;
            bool rightHidden = rightApp && rightApp.isHidden;

            if (leftHidden || rightHidden) {
                // Unhide both apps first
                if (leftHidden) [leftApp unhide];
                if (rightHidden) [rightApp unhide];

                // Wait for unhide to complete
                usleep(100000); // 100ms

                // Restore to their original sides (with delay between)
                saveStateForUndo({lastLeftWindow, lastRightWindow});
                resizeWindowLeft(lastLeftWindow.pid, lastLeftWindow.windowTitle);
                usleep(50000); // 50ms between resizes
                resizeWindowRight(lastRightWindow.pid, lastRightWindow.windowTitle);
                return;
            }
        }
    }

    // Normal split: get last two focused windows
    auto windows = windowHistory.getLastTwo();

    if (windows.size() < 2) {
        resizeCurrentFullscreen();
        return;
    }

    // Determine which window is on the left by checking their X positions
    WindowState state0, state1;
    bool got0 = getWindowState(windows[0].pid, windows[0].windowTitle, state0);
    bool got1 = getWindowState(windows[1].pid, windows[1].windowTitle, state1);

    WindowInfo leftWin = windows[0];
    WindowInfo rightWin = windows[1];

    // If we got both positions, sort by X coordinate
    if (got0 && got1) {
        if (state0.position.x > state1.position.x) {
            // Swap - window 1 is actually on the left
            leftWin = windows[1];
            rightWin = windows[0];
        }
    }

    saveStateForUndo({leftWin, rightWin});
    lastResizedWindows = {leftWin, rightWin};
    lastLeftWindow = leftWin;
    lastRightWindow = rightWin;

    resizeWindowLeft(leftWin.pid, leftWin.windowTitle);
    usleep(50000); // 50ms between resizes
    resizeWindowRight(rightWin.pid, rightWin.windowTitle);
}

void hideLastResizedWindows() {
    WindowInfo currentWindow = getCurrentWindow();

    // Check if current window is fullscreen (covering entire screen)
    WindowState currentState;
    bool isFullscreen = false;
    if (currentWindow.pid > 0 && getWindowState(currentWindow.pid, currentWindow.windowTitle, currentState)) {
        @autoreleasepool {
            NSRect screenFrame = [[NSScreen mainScreen] frame];
            NSRect visibleFrame = [[NSScreen mainScreen] visibleFrame];

            // Window is fullscreen if it covers the visible area (or most of it)
            if (currentState.size.width >= visibleFrame.size.width * 0.95 &&
                currentState.size.height >= visibleFrame.size.height * 0.95) {
                isFullscreen = true;
            }
        }
    }

    std::vector<WindowInfo> windowsToHide;

    // If current window is fullscreen, just hide it
    if (isFullscreen && currentWindow.pid > 0) {
        windowsToHide = {currentWindow};
        lastFullscreenWindow = currentWindow;
        lastHideWasFullscreen = true;
    } else {
        lastHideWasFullscreen = false;
        // Otherwise, use the tracked left/right windows
        if (lastLeftWindow.pid > 0) {
            windowsToHide.push_back(lastLeftWindow);
        }
        if (lastRightWindow.pid > 0 && lastRightWindow.pid != lastLeftWindow.pid) {
            windowsToHide.push_back(lastRightWindow);
        }

        // Fallback to lastResizedWindows or current window
        if (windowsToHide.empty()) {
            windowsToHide = lastResizedWindows;
        }
        if (windowsToHide.empty()) {
            if (currentWindow.pid <= 0) return;
            if (currentWindow.appName == "Finder") return;
            windowsToHide = {currentWindow};
        }
    }

    saveStateForUndo(windowsToHide);

    // Hide each unique app with small delay between
    std::set<pid_t> hiddenPIDs;
    for (const auto& win : windowsToHide) {
        if (win.appName == "Finder") continue;
        if (hiddenPIDs.find(win.pid) == hiddenPIDs.end()) {
            hideWindow(win.pid, win.windowTitle);
            hiddenPIDs.insert(win.pid);
            usleep(30000); // 30ms between hides
        }
    }
}

void undoLastResize() {
    if (undoHistory.empty()) return;

    auto statesToRestore = undoHistory.front();
    undoHistory.pop_front();

    std::vector<WindowState> currentStates;
    for (const auto& state : statesToRestore) {
        WindowState current;
        if (getWindowState(state.pid, state.windowTitle, current)) {
            currentStates.push_back(current);
        }
    }

    if (!currentStates.empty()) {
        undoHistory.push_front(currentStates);
    }

    for (const auto& state : statesToRestore) {
        restoreWindow(state);
    }
}

// ===============================
// Keyboard Event Handler
// ===============================
CFMachPortRef g_eventTap = NULL;
dispatch_queue_t g_windowQueue = NULL;
std::atomic<bool> g_operationPending{false};

CGEventRef eventCallback(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *refcon) {
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        NSLog(@"Event tap was disabled, re-enabling...");
        if (g_eventTap) {
            CGEventTapEnable(g_eventTap, true);
        }
        return event;
    }

    if (type != kCGEventKeyDown) return event;

    // Skip if an operation is already pending (debounce rapid key presses)
    if (g_operationPending.exchange(true)) {
        return event;
    }

    CGEventFlags flags = CGEventGetFlags(event);
    int keycode = (int)CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);

    // Dispatch window operations to a background queue to keep event tap responsive
    void (^operation)(void) = nil;

    if (matchesKeybinding(keycode, flags, "resizeLeft")) {
        operation = ^{ resizeCurrentLeft(); };
    }
    else if (matchesKeybinding(keycode, flags, "resizeRight")) {
        operation = ^{ resizeCurrentRight(); };
    }
    else if (matchesKeybinding(keycode, flags, "split")) {
        operation = ^{ splitLastTwoWindows(); };
    }
    else if (matchesKeybinding(keycode, flags, "hide")) {
        operation = ^{ hideLastResizedWindows(); };
    }
    else if (matchesKeybinding(keycode, flags, "fullscreen")) {
        operation = ^{ resizeCurrentFullscreen(); };
    }
    else if (matchesKeybinding(keycode, flags, "undo")) {
        operation = ^{ undoLastResize(); };
    }

    if (operation) {
        dispatch_async(g_windowQueue, ^{
            operation();
            // Small delay before allowing next operation (debounce)
            usleep(50000); // 50ms
            g_operationPending = false;
        });
    } else {
        g_operationPending = false;
    }

    return event;
}

// ===============================
// App Delegate (runs in background)
// ===============================
@interface AppDelegate : NSObject <NSApplicationDelegate>
- (void)setupEventTapWithRetries:(int)retriesLeft delay:(NSTimeInterval)delay;
@end

@implementation AppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    // No menu bar icon - WindowResizerSettings.app provides the UI
    // This app runs invisibly in the background

    // Initialize focus tracker
    g_focusTracker = [[FocusTracker alloc] init];

    // Create a serial queue for window operations (keeps event tap responsive)
    g_windowQueue = dispatch_queue_create("com.windowresizer.operations", DISPATCH_QUEUE_SERIAL);

    // Load keybindings
    loadKeybindingsFromConfig();
    setupConfigFileWatcher();

    // Set up workspace observer for app switches
    NSWorkspace *workspace = [NSWorkspace sharedWorkspace];
    [[workspace notificationCenter] addObserver:self
                                       selector:@selector(applicationDidActivate:)
                                           name:NSWorkspaceDidActivateApplicationNotification
                                         object:nil];

    // Get initial focused window
    NSRunningApplication *frontApp = [workspace frontmostApplication];
    if (frontApp) {
        pid_t pid = frontApp.processIdentifier;
        updateWindowInfo(pid);
        setupObserverForApp(pid);
    }

    // Try to set up keyboard event tap with retries (handles startup timing issues)
    // Don't prompt here - we'll show a clear error if event tap creation fails
    [self setupEventTapWithRetries:5 delay:2.0];
}

- (void)setupEventTapWithRetries:(int)retriesLeft delay:(NSTimeInterval)delay {
    CFMachPortRef eventTap = CGEventTapCreate(
        kCGSessionEventTap,
        kCGHeadInsertEventTap,
        kCGEventTapOptionDefault,
        CGEventMaskBit(kCGEventKeyDown),
        eventCallback,
        nullptr
    );

    if (!eventTap) {
        NSLog(@"Failed to create event tap. Retries left: %d", retriesLeft);

        if (retriesLeft > 0) {
            // Retry after delay - accessibility may not be ready yet at startup
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                          dispatch_get_main_queue(), ^{
                [self setupEventTapWithRetries:retriesLeft - 1 delay:delay];
            });
            return;
        }

        // All retries exhausted - show clear error
        NSLog(@"ERROR: Failed to create event tap after all retries!");
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = @"WindowResizer Needs Accessibility Permission";
        alert.informativeText = @"Please add \"WindowResizer\" (not WindowResizerSettings) to:\n\nSystem Settings → Privacy & Security → Accessibility\n\nThen restart the app.";
        [alert addButtonWithTitle:@"Open System Settings"];
        [alert addButtonWithTitle:@"Quit"];

        NSModalResponse response = [alert runModal];
        if (response == NSAlertFirstButtonReturn) {
            // Open Accessibility preferences
            [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"]];
        }
        [[NSApplication sharedApplication] terminate:nil];
        return;
    }

    // Store globally so we can re-enable if it gets disabled by timeout
    g_eventTap = eventTap;

    CGEventTapEnable(eventTap, true);
    CFRunLoopSourceRef runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, eventTap, 0);
    CFRunLoopAddSource(CFRunLoopGetCurrent(), runLoopSource, kCFRunLoopCommonModes);

    NSLog(@"WindowResizer started successfully");
    NSLog(@"Event tap created and listening for keyboard shortcuts");

    // Log loaded keybindings
    for (const auto& kb : keybindings) {
        NSLog(@"Keybinding: %s -> keycode=%d, modifiers=%llu",
              kb.first.c_str(), kb.second.keycode, (unsigned long long)kb.second.modifiers);
    }
}

- (void)applicationDidActivate:(NSNotification *)notification {
    NSDictionary *userInfo = notification.userInfo;
    NSRunningApplication *app = userInfo[NSWorkspaceApplicationKey];

    if (app) {
        pid_t pid = app.processIdentifier;
        updateWindowInfo(pid);
        setupObserverForApp(pid);
    }
}

@end

// ===============================
// Main
// ===============================
int main(int argc, const char * argv[]) {
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];

        AppDelegate *delegate = [[AppDelegate alloc] init];
        [app setDelegate:delegate];

        [app run];
    }
    return 0;
}
