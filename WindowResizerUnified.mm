// WindowResizerUnified.mm - Single unified app combining server + client + menu bar
#import <Cocoa/Cocoa.h>
#import <ApplicationServices/ApplicationServices.h>
#include <iostream>
#include <string>
#include <deque>
#include <vector>
#include <map>
#include <fstream>
#include <sstream>
#include <pwd.h>
#include <fcntl.h>
#include <dispatch/dispatch.h>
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
    auto windows = windowHistory.getLastTwo();

    if (windows.size() < 2) {
        resizeCurrentFullscreen();
        return;
    }

    saveStateForUndo(windows);
    lastResizedWindows = windows;

    resizeWindowLeft(windows[0].pid, windows[0].windowTitle);
    resizeWindowRight(windows[1].pid, windows[1].windowTitle);
}

void hideLastResizedWindows() {
    std::vector<WindowInfo> windowsToHide = lastResizedWindows;

    if (windowsToHide.empty()) {
        WindowInfo info = getCurrentWindow();
        if (info.pid <= 0) return;
        windowsToHide = {info};
    }

    saveStateForUndo(windowsToHide);
    lastResizedWindows = windowsToHide;

    for (const auto& win : windowsToHide) {
        hideWindow(win.pid, win.windowTitle);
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
CGEventRef eventCallback(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *refcon) {
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        CGEventTapEnable((CFMachPortRef)refcon, true);
        return event;
    }

    if (type != kCGEventKeyDown) return event;

    CGEventFlags flags = CGEventGetFlags(event);
    int keycode = (int)CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);

    if (matchesKeybinding(keycode, flags, "resizeLeft")) {
        resizeCurrentLeft();
    }
    else if (matchesKeybinding(keycode, flags, "resizeRight")) {
        resizeCurrentRight();
    }
    else if (matchesKeybinding(keycode, flags, "split")) {
        splitLastTwoWindows();
    }
    else if (matchesKeybinding(keycode, flags, "hide")) {
        hideLastResizedWindows();
    }
    else if (matchesKeybinding(keycode, flags, "fullscreen")) {
        resizeCurrentFullscreen();
    }
    else if (matchesKeybinding(keycode, flags, "undo")) {
        undoLastResize();
    }

    return event;
}

// ===============================
// Helper to format keybinding for display
// ===============================
std::string formatKeybinding(const std::string& action) {
    auto it = keybindings.find(action);
    if (it == keybindings.end()) return "Not set";

    const auto& binding = it->second;
    std::string result;

    if (binding.modifiers & kCGEventFlagMaskControl) result += "Ctrl+";
    if (binding.modifiers & kCGEventFlagMaskCommand) result += "Cmd+";
    if (binding.modifiers & kCGEventFlagMaskAlternate) result += "Opt+";
    if (binding.modifiers & kCGEventFlagMaskShift) result += "Shift+";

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
// App Delegate with Menu Bar
// ===============================
@interface AppDelegate : NSObject <NSApplicationDelegate>
@property (strong) NSStatusItem *statusItem;
@end

@implementation AppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    // Set up menu bar icon
    self.statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    self.statusItem.button.image = [NSImage imageWithSystemSymbolName:@"rectangle.split.2x1"
                                                     accessibilityDescription:@"WindowResizer"];

    // Create menu
    NSMenu *menu = [[NSMenu alloc] init];

    // Header
    NSMenuItem *header = [[NSMenuItem alloc] initWithTitle:@"Window Resizer" action:nil keyEquivalent:@""];
    [header setEnabled:NO];
    [menu addItem:header];
    [menu addItem:[NSMenuItem separatorItem]];

    // Keybinding display
    [menu addItemWithTitle:[NSString stringWithFormat:@"Left Half:  %s", formatKeybinding("resizeLeft").c_str()] action:nil keyEquivalent:@""];
    [menu addItemWithTitle:[NSString stringWithFormat:@"Right Half:  %s", formatKeybinding("resizeRight").c_str()] action:nil keyEquivalent:@""];
    [menu addItemWithTitle:[NSString stringWithFormat:@"Split:  %s", formatKeybinding("split").c_str()] action:nil keyEquivalent:@""];
    [menu addItemWithTitle:[NSString stringWithFormat:@"Fullscreen:  %s", formatKeybinding("fullscreen").c_str()] action:nil keyEquivalent:@""];
    [menu addItemWithTitle:[NSString stringWithFormat:@"Hide:  %s", formatKeybinding("hide").c_str()] action:nil keyEquivalent:@""];
    [menu addItemWithTitle:[NSString stringWithFormat:@"Undo:  %s", formatKeybinding("undo").c_str()] action:nil keyEquivalent:@""];

    [menu addItem:[NSMenuItem separatorItem]];
    [menu addItemWithTitle:@"Settings..." action:@selector(openSettings:) keyEquivalent:@","];
    [menu addItem:[NSMenuItem separatorItem]];
    [menu addItemWithTitle:@"Quit" action:@selector(quit:) keyEquivalent:@"q"];

    self.statusItem.menu = menu;

    // Initialize focus tracker
    g_focusTracker = [[FocusTracker alloc] init];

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

    // Set up keyboard event tap
    CFMachPortRef eventTap = CGEventTapCreate(
        kCGSessionEventTap,
        kCGHeadInsertEventTap,
        kCGEventTapOptionDefault,
        CGEventMaskBit(kCGEventKeyDown),
        eventCallback,
        nullptr
    );

    if (!eventTap) {
        NSLog(@"ERROR: Failed to create event tap! Grant Accessibility permissions.");
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = @"Accessibility Permission Required";
        alert.informativeText = @"Please grant Accessibility permission in System Preferences > Security & Privacy > Privacy > Accessibility";
        [alert runModal];
        return;
    }

    CGEventTapEnable(eventTap, true);
    CFRunLoopSourceRef runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, eventTap, 0);
    CFRunLoopAddSource(CFRunLoopGetCurrent(), runLoopSource, kCFRunLoopCommonModes);

    NSLog(@"WindowResizer started successfully");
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

- (void)openSettings:(id)sender {
    // Try to open the settings app
    NSString *settingsPath = [[[NSBundle mainBundle] bundlePath] stringByDeletingLastPathComponent];
    settingsPath = [settingsPath stringByAppendingPathComponent:@"WindowResizerSettings.app"];

    if ([[NSFileManager defaultManager] fileExistsAtPath:settingsPath]) {
        [[NSWorkspace sharedWorkspace] openApplicationAtURL:[NSURL fileURLWithPath:settingsPath]
                                              configuration:[NSWorkspaceOpenConfiguration configuration]
                                          completionHandler:nil];
    } else {
        // Try alternate location
        NSString *altPath = @"/Applications/WindowResizerSettings.app";
        if ([[NSFileManager defaultManager] fileExistsAtPath:altPath]) {
            [[NSWorkspace sharedWorkspace] openApplicationAtURL:[NSURL fileURLWithPath:altPath]
                                                  configuration:[NSWorkspaceOpenConfiguration configuration]
                                              completionHandler:nil];
        } else {
            NSAlert *alert = [[NSAlert alloc] init];
            alert.messageText = @"Settings App Not Found";
            alert.informativeText = @"WindowResizerSettings.app not found. Run build.sh to build it.";
            [alert runModal];
        }
    }
}

- (void)quit:(id)sender {
    [NSApp terminate:nil];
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
