// WindowResizerUnified.mm - the shortcut handling: global hotkeys, focus tracking,
// window actions, window picker. Started by the app (WindowResizerApp.swift)
// through WindowResizerService.h.
//
// Threading: everything (event tap, focus notifications, config reloads, window
// actions, the settings panel) runs on the main thread, so the shared state
// below needs no locking.
// The event tap callback only decides whether a key is a hotkey and queues the
// action, so it always returns quickly.
#import <Cocoa/Cocoa.h>
#import <ApplicationServices/ApplicationServices.h>
#import <CoreServices/CoreServices.h>
#include <algorithm>
#include <deque>
#include <vector>
#include <map>
#include <set>
#include <string>
#include <unistd.h>
#include <os/log.h>
#include "WindowResizerService.h"
#include "WindowResizer.h"
#include "WindowCarousel.h"
#include "Snapshot.h"

// Unlike NSLog, these show their arguments in Console / `log show`
// (NSLog redacts strings as <private>). View with:
//   /usr/bin/log show --last 10m --predicate 'subsystem == "com.windowresizer.app"'
static os_log_t serviceLog() {
    static os_log_t log = os_log_create("com.windowresizer.app", "service");
    return log;
}
#define LOG(fmt, ...) os_log(serviceLog(), fmt, ##__VA_ARGS__)

static NSString *const kFinderBundleID = @"com.apple.finder";

// ===============================
// Actions & keybindings
// ===============================
enum class Action { None, ResizeLeft, ResizeRight, SplitSideBySide, SplitStacked, Hide, Unhide, Fullscreen, Undo, Redo, RestoreSnapshot };

struct Keybinding {
    int keycode;  // -1: a modifier chord, run when the modifiers are let go
    CGEventFlags modifiers;
    bool enabled = true;  // "enabled": false in the config turns the shortcut off
};

static const std::vector<std::pair<std::string, Action>> kActionNames = {
    {"resizeLeft", Action::ResizeLeft},
    {"resizeRight", Action::ResizeRight},
    {"splitSideBySide", Action::SplitSideBySide},
    {"splitStacked", Action::SplitStacked},
    {"hide", Action::Hide},
    {"unhide", Action::Unhide},
    {"fullscreen", Action::Fullscreen},
    {"undo", Action::Undo},
    {"redo", Action::Redo},
    {"restoreSnapshot", Action::RestoreSnapshot},
};

static const CGEventFlags kModifierMask =
    kCGEventFlagMaskControl | kCGEventFlagMaskCommand | kCGEventFlagMaskAlternate | kCGEventFlagMaskShift;
// Which Shift key is down: device-dependent bits in the same flags
// (NX_DEVICELSHIFTKEYMASK / NX_DEVICERSHIFTKEYMASK). "leftShift" / "rightShift"
// in the config ask for one side; plain "shift" takes either.
static const CGEventFlags kLeftShift = 0x2;
static const CGEventFlags kRightShift = 0x4;
static const CGEventFlags kShiftSides = kLeftShift | kRightShift;

// Same modifiers held as wanted, and the wanted Shift side if it names one.
static bool modifiersMatch(CGEventFlags held, CGEventFlags wanted) {
    if ((held & kModifierMask) != (wanted & kModifierMask)) return false;
    CGEventFlags side = wanted & kShiftSides;
    return !side || (held & kShiftSides) == side;
}

static std::map<Action, Keybinding> g_keybindings;

// Window picker: press this modifier chord to open the carousel.
static bool g_pickerEnabled = true;
static CGEventFlags g_pickerModifiers = 0;
static const CGEventFlags kDefaultPickerModifiers =
    kCGEventFlagMaskControl | kCGEventFlagMaskAlternate | kCGEventFlagMaskCommand;

static WindowCarousel *g_carousel = nil;

static Snapshot g_snapshot;  // the first of the config's "snapshots"

// Previews need Screen Recording. Ask once per launch while the picker is on;
// macOS only shows its prompt the first time, after that it's System Settings.
static void requestScreenCaptureIfNeeded() {
    static bool asked = false;
    if (asked || !g_pickerEnabled) return;
    if (CGPreflightScreenCaptureAccess()) return;
    asked = true;
    LOG("Window previews need Screen Recording permission; asking");
    dispatch_async(dispatch_get_main_queue(), ^{ CGRequestScreenCaptureAccess(); });
}

static CGEventFlags parseModifierList(NSArray *mods) {
    CGEventFlags flags = 0;
    for (id m in mods) {
        if (![m isKindOfClass:[NSString class]]) continue;
        NSString *mod = [m lowercaseString];
        if ([mod isEqualToString:@"control"] || [mod isEqualToString:@"ctrl"]) flags |= kCGEventFlagMaskControl;
        else if ([mod isEqualToString:@"command"] || [mod isEqualToString:@"cmd"]) flags |= kCGEventFlagMaskCommand;
        else if ([mod isEqualToString:@"option"] || [mod isEqualToString:@"alt"]) flags |= kCGEventFlagMaskAlternate;
        else if ([mod isEqualToString:@"shift"]) flags |= kCGEventFlagMaskShift;
        else if ([mod isEqualToString:@"leftshift"]) flags |= kCGEventFlagMaskShift | kLeftShift;
        else if ([mod isEqualToString:@"rightshift"]) flags |= kCGEventFlagMaskShift | kRightShift;
    }
    return flags;
}

static std::map<Action, Keybinding> defaultKeybindings() {
    const CGEventFlags mods = kCGEventFlagMaskControl | kCGEventFlagMaskCommand;
    return {
        {Action::ResizeLeft, {123, mods}},   // Left arrow
        {Action::ResizeRight, {124, mods}},  // Right arrow
        {Action::SplitSideBySide, {44, mods}},  // the / key
        {Action::SplitStacked, {27, mods}},     // the - key
        {Action::Hide, {125, mods}},            // Down arrow
        {Action::Unhide, {126, mods}},          // Up arrow
        {Action::Fullscreen, {36, mods}},    // Return
        // The , and . keys (labelled < and >), without Shift.
        {Action::Undo, {43, mods}},
        {Action::Redo, {47, mods}},
        {Action::RestoreSnapshot, {-1, kCGEventFlagMaskControl | kCGEventFlagMaskAlternate | kCGEventFlagMaskShift | kLeftShift}},
    };
}

static NSString *configDirectory() {
    return [NSHomeDirectory() stringByAppendingPathComponent:@".config/windowresizer"];
}

static NSString *configPath() {
    return [configDirectory() stringByAppendingPathComponent:@"config.json"];
}

static void loadKeybindings() {
    std::map<Action, Keybinding> bindings = defaultKeybindings();
    bool configHasRedo = false;
    bool pickerEnabled = true;
    CGEventFlags pickerModifiers = kDefaultPickerModifiers;
    Snapshot snapshot;

    NSData *data = [NSData dataWithContentsOfFile:configPath()];
    if (data) {
        NSError *error = nil;
        id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:&error];
        if (![root isKindOfClass:[NSDictionary class]]) {
            NSLog(@"[Config] Ignoring unreadable config (%@), using defaults", error.localizedDescription);
        } else {
            // The settings app writes {"keybindings": {...}}; also accept the
            // bindings at the top level, as older READMEs showed.
            NSDictionary *dict = root;
            NSDictionary *picker = dict[@"windowPicker"];
            if ([picker isKindOfClass:[NSDictionary class]]) {
                if ([picker[@"enabled"] isKindOfClass:[NSNumber class]]) pickerEnabled = [picker[@"enabled"] boolValue];
                if ([picker[@"modifiers"] isKindOfClass:[NSArray class]]) pickerModifiers = parseModifierList(picker[@"modifiers"]);
            }
            NSArray *snapshots = dict[@"snapshots"];
            if ([snapshots isKindOfClass:[NSArray class]] && [snapshots.firstObject isKindOfClass:[NSDictionary class]]) {
                snapshot = parseSnapshot(((NSDictionary *)snapshots.firstObject)[@"windows"]);
            }
            if ([dict[@"keybindings"] isKindOfClass:[NSDictionary class]]) dict = dict[@"keybindings"];

            for (const auto& entry : kActionNames) {
                NSDictionary *b = dict[@(entry.first.c_str())];
                if (![b isKindOfClass:[NSDictionary class]]) continue;
                NSNumber *keycode = b[@"keycode"];
                NSArray *mods = b[@"modifiers"];
                if (![keycode isKindOfClass:[NSNumber class]] || ![mods isKindOfClass:[NSArray class]]) continue;

                NSNumber *enabled = b[@"enabled"];
                bool on = ![enabled isKindOfClass:[NSNumber class]] || enabled.boolValue;
                bindings[entry.second] = {keycode.intValue, parseModifierList(mods), on};
                if (entry.second == Action::Redo) configHasRedo = true;
            }
        }
    }

    // Configs from before redo existed: redo = the . key with your undo's modifiers.
    if (!configHasRedo) {
        bindings[Action::Redo] = {47, bindings[Action::Undo].modifiers};
    }

    g_keybindings = bindings;
    g_pickerEnabled = pickerEnabled;
    g_pickerModifiers = pickerModifiers ? pickerModifiers : kDefaultPickerModifiers;
    g_snapshot = snapshot;
    requestScreenCaptureIfNeeded();
    LOG("Snapshot: %zu windows", g_snapshot.size());
    LOG("Window picker: %{public}s, modifiers=0x%llx", g_pickerEnabled ? "on" : "off",
        (unsigned long long)g_pickerModifiers);
    for (const auto& entry : kActionNames) {
        const Keybinding& kb = g_keybindings[entry.second];
        NSLog(@"[Config] %s -> keycode=%d modifiers=0x%llx%s", entry.first.c_str(), kb.keycode,
              (unsigned long long)kb.modifiers, kb.enabled ? "" : " (off)");
    }
}

static Action matchAction(int keycode, CGEventFlags flags) {
    for (const auto& entry : g_keybindings) {
        if (entry.second.enabled && entry.second.keycode == keycode && modifiersMatch(flags, entry.second.modifiers)) {
            return entry.first;
        }
    }
    return Action::None;
}

// Watch the config *directory* with FSEvents so in-place writes, atomic
// replaces (rename over the file) and first-time creation are all picked up.
static FSEventStreamRef g_configStream = nullptr;

static void configChanged(ConstFSEventStreamRef, void *, size_t count, void *paths,
                          const FSEventStreamEventFlags[], const FSEventStreamEventId[]) {
    NSArray *changed = (__bridge NSArray *)paths;
    for (NSString *path in changed) {
        if ([path.lastPathComponent isEqualToString:@"config.json"]) {
            NSLog(@"[Config] Change detected, reloading");
            loadKeybindings();
            return;
        }
    }
}

static void startConfigWatcher() {
    [[NSFileManager defaultManager] createDirectoryAtPath:configDirectory()
                              withIntermediateDirectories:YES attributes:nil error:nil];
    NSArray *paths = @[configDirectory()];
    g_configStream = FSEventStreamCreate(kCFAllocatorDefault, configChanged, nullptr,
                                         (__bridge CFArrayRef)paths, kFSEventStreamEventIdSinceNow, 0.2,
                                         kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes);
    if (!g_configStream) {
        NSLog(@"[Config] Could not watch %@", configDirectory());
        return;
    }
    FSEventStreamSetDispatchQueue(g_configStream, dispatch_get_main_queue());
    FSEventStreamStart(g_configStream);
}

// ===============================
// Window tracking (main thread only)
// ===============================
static const size_t kMaxRecentWindows = 10;
static const size_t kMaxUndo = 20;
// Switching to a window saves (for undo) it and up to this many windows that
// were in front of it.
static const size_t kMaxPickUndoWindows = 12;

// One undo/redo step: how the windows an action touched were, and which
// window you were in.
struct HistoryStep {
    std::vector<WindowState> windows;  // front to back, as they were stacked
    Window focused;
};

static std::deque<Window> g_recentWindows;  // most recently focused first, no duplicates
static std::deque<HistoryStep> g_undo;      // most recent first
static std::deque<HistoryStep> g_redo;      // most recent first; cleared by any new action
static std::vector<Window> g_lastSplit;              // {left, right} from the last split
static std::vector<WindowState> g_lastHide;          // what the last hide hid, for unhide to bring back
static Window g_lastHideFocus;                       // the window you were in when you hid them

// The settings panel is part of this app.
static bool isOwnApp(pid_t pid) {
    return pid == getpid();
}

static bool isFinder(pid_t pid) {
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    return app && [app.bundleIdentifier isEqualToString:kFinderBundleID];
}

static void noteFocusedWindow(const Window& w) {
    if (!w || isOwnApp(w.pid)) return;
    for (auto it = g_recentWindows.begin(); it != g_recentWindows.end(); ++it) {
        if (*it == w) { g_recentWindows.erase(it); break; }
    }
    g_recentWindows.push_front(w);
    if (g_recentWindows.size() > kMaxRecentWindows) g_recentWindows.pop_back();
}

static void pruneRecentWindows() {
    for (auto it = g_recentWindows.begin(); it != g_recentWindows.end();) {
        it = isWindowAlive(*it) ? it + 1 : g_recentWindows.erase(it);
    }
}

// Asked live at the moment of the hotkey, not taken from tracked state.
static Window currentWindow() {
    NSRunningApplication *front = [[NSWorkspace sharedWorkspace] frontmostApplication];
    if (!front || isOwnApp(front.processIdentifier)) return Window();
    return focusedWindowOfApp(front.processIdentifier);
}

static AXObserverRef g_observer = nullptr;

static void focusedWindowChanged(AXObserverRef, AXUIElementRef element, CFStringRef, void *) {
    // For this notification the element is the newly focused window itself.
    Window w = windowFromElement(element);
    if (!w) {
        pid_t pid = 0;
        if (AXUIElementGetPid(element, &pid) == kAXErrorSuccess) w = focusedWindowOfApp(pid);
    }
    noteFocusedWindow(w);
}

static void observeApp(pid_t pid) {
    if (g_observer) {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(g_observer), kCFRunLoopDefaultMode);
        CFRelease(g_observer);
        g_observer = nullptr;
    }

    AXObserverRef observer = nullptr;
    if (AXObserverCreate(pid, focusedWindowChanged, &observer) != kAXErrorSuccess) return;

    AXUIElementRef app = AXUIElementCreateApplication(pid);
    AXError err = AXObserverAddNotification(observer, app, kAXFocusedWindowChangedNotification, nullptr);
    CFRelease(app);

    if (err != kAXErrorSuccess) {
        CFRelease(observer);
        return;
    }
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), kCFRunLoopDefaultMode);
    g_observer = observer;
}

// ===============================
// Window actions (main thread only)
// ===============================
// Sort front to back by the current on-screen stacking order. Windows that
// aren't on screen (minimized, hidden app, another Space) go last.
static void sortFrontToBack(std::vector<WindowState>& states) {
    std::vector<CGWindowID> order = onScreenWindowIDs();
    auto rank = [&](const WindowState& s) {
        CGWindowID id = windowNumber(s.window);
        for (size_t i = 0; i < order.size(); i++) {
            if (order[i] == id) return i;
        }
        return order.size();
    };
    std::vector<std::pair<size_t, WindowState>> ranked;
    for (const auto& s : states) ranked.push_back({rank(s), s});
    std::stable_sort(ranked.begin(), ranked.end(),
                     [](const auto& a, const auto& b) { return a.first < b.first; });
    states.clear();
    for (const auto& r : ranked) states.push_back(r.second);
}

static HistoryStep captureStep(const std::vector<Window>& windows) {
    HistoryStep step;
    for (const auto& w : windows) {
        bool seen = false;
        for (const auto& s : step.windows) seen = seen || s.window == w;
        WindowState s;
        if (!seen && getWindowState(w, s)) step.windows.push_back(s);
    }
    sortFrontToBack(step.windows);
    step.focused = currentWindow();
    return step;
}

static void pushBounded(std::deque<HistoryStep>& stack, const HistoryStep& step) {
    if (step.windows.empty()) return;
    stack.push_front(step);
    if (stack.size() > kMaxUndo) stack.pop_back();
}

// Called by every action before it changes anything.
static void pushUndo(const std::vector<Window>& windows) {
    pushBounded(g_undo, captureStep(windows));
    g_redo.clear();  // a new action starts a new history branch
}

// Put the windows back as the step saved them: hidden / minimized / frame,
// then raise them back to front so they end up stacked in the saved order,
// then focus the window you were in. Returns how many windows it restored.
static size_t restoreStep(const HistoryStep& step) {
    size_t restored = restoreWindowStates(step.windows);

    for (auto it = step.windows.rbegin(); it != step.windows.rend(); ++it) {
        if (!it->appHidden && !it->minimized && isWindowAlive(it->window)) raiseWindow(it->window);
    }
    const Window& f = step.focused;
    if (isWindowAlive(f) && !isAppHidden(f.pid) && !isWindowMinimized(f)) focusWindow(f);
    return restored;
}

static void place(Placement p) {
    Window w = currentWindow();
    if (!w) return;
    pushUndo({w});
    placeWindow(w, p);
}

// If the apps the last hide hid are still hidden, bring their windows back
// exactly where they were. Returns true if it did.
static bool restoreLastHide() {
    std::vector<WindowState> hidden;
    hidden.swap(g_lastHide);
    Window focus = g_lastHideFocus;
    g_lastHideFocus = Window();

    bool anyStillHidden = false;
    std::vector<Window> windows;
    for (const auto& s : hidden) {
        if (!isWindowAlive(s.window)) continue;
        windows.push_back(s.window);
        if (isAppHidden(s.window.pid)) anyStillHidden = true;
    }
    if (!anyStillHidden) return false;

    pushUndo(windows);
    for (const auto& w : windows) unhideApp(w.pid);
    usleep(100000);  // let the apps finish unhiding before moving their windows

    for (const auto& s : hidden) {
        if (!isWindowAlive(s.window)) continue;
        setWindowFrame(s.window, s.frame);
        raiseWindow(s.window);
    }
    // Unhiding doesn't activate the apps; without this, focus stays wherever
    // macOS moved it on hide, and the next hide acts on that app instead.
    if (isWindowAlive(focus)) focusWindow(focus);
    return true;
}

// The window you're in and the one you were in before it, each on half the
// screen: side by side, or stacked (top / bottom). Whichever is already further
// left (or higher up) goes first; if the two are already split that way, they
// swap. The window you're in stays on top.
static void split(bool stacked) {
    Window current = currentWindow();
    noteFocusedWindow(current);
    pruneRecentWindows();

    if (g_recentWindows.size() < 2) {
        place(Placement::Full);
        return;
    }

    Window a = g_recentWindows[0];  // the window you're in
    Window b = g_recentWindows[1];  // the one before it

    Placement firstHalf = stacked ? Placement::Top : Placement::Left;
    Placement secondHalf = stacked ? Placement::Bottom : Placement::Right;
    Window first = a, second = b;
    CGRect fa, fb;
    if (!isAppHidden(b.pid) && windowIsPlaced(a, firstHalf) && windowIsPlaced(b, secondHalf)) {
        first = b;  // already split this way: swap
        second = a;
    } else if (!isAppHidden(b.pid) && windowIsPlaced(b, firstHalf) && windowIsPlaced(a, secondHalf)) {
        // already split this way, the other way round: swap
    } else if (getWindowFrame(a, fa) && getWindowFrame(b, fb) &&
               (stacked ? CGRectGetMidY(fa) > CGRectGetMidY(fb) : CGRectGetMidX(fa) > CGRectGetMidX(fb))) {
        first = b;
        second = a;
    }

    pushUndo({first, second});
    unhideApp(b.pid);
    placeWindow(first, firstHalf);
    placeWindow(second, secondHalf);
    raiseWindow(a);  // keep the window you were in on top
    g_lastSplit = {first, second};
}

// Up undoes Down: bring back what the last hide hid.
static void unhide() {
    if (!restoreLastHide()) {
        LOG("Unhide: nothing hidden by the last hide");
        NSBeep();
    }
}

static void hide() {
    Window current = currentWindow();
    if (!current) return;

    // Hide the split pair only if you're in one of its windows and haven't
    // since made that window fill the screen; otherwise just the current app.
    std::vector<Window> targets = {current};
    bool inPair = false;
    for (const auto& w : g_lastSplit) inPair = inPair || w == current;
    if (inPair && !windowFillsScreen(current)) {
        targets.clear();
        for (const auto& w : g_lastSplit) {
            if (isWindowAlive(w)) targets.push_back(w);
        }
    }

    std::vector<Window> toHide;
    std::set<pid_t> pids;
    for (const auto& w : targets) {
        if (isFinder(w.pid) || pids.count(w.pid)) continue;
        pids.insert(w.pid);
        toHide.push_back(w);
    }
    if (toHide.empty()) return;

    pushUndo(toHide);
    std::vector<WindowState> before;
    for (const auto& w : toHide) {
        WindowState s;
        if (getWindowState(w, s)) before.push_back(s);
    }
    for (const auto& w : toHide) hideApp(w.pid);
    g_lastHide = before;
    g_lastHideFocus = current;
}

// Move one step from `from` to `to`: remember how the windows are now (so
// the step can be reversed), then put them back as they were. Steps whose
// windows have all been closed are skipped.
static void moveInHistory(std::deque<HistoryStep>& from, std::deque<HistoryStep>& to) {
    while (!from.empty()) {
        HistoryStep saved = from.front();
        from.pop_front();

        std::vector<Window> windows;
        for (const auto& s : saved.windows) {
            if (isWindowAlive(s.window)) windows.push_back(s.window);
        }
        if (windows.empty()) {
            LOG("Skipping a step whose windows were all closed");
            continue;
        }

        pushBounded(to, captureStep(windows));
        size_t restored = restoreStep(saved);
        LOG("Restored %zu of %zu window(s)", restored, saved.windows.size());
        return;
    }
}

static void undo() {
    LOG("Undo: %zu step(s) to undo, %zu to redo", g_undo.size(), g_redo.size());
    if (g_undo.empty()) LOG("Undo: nothing to undo (history is empty, e.g. after a restart)");
    moveInHistory(g_undo, g_redo);
}

static void redo() {
    LOG("Redo: %zu step(s) to redo, %zu to undo", g_redo.size(), g_undo.size());
    if (g_redo.empty()) LOG("Redo: nothing to redo (any new action clears it)");
    moveInHistory(g_redo, g_undo);
}

// Put the saved windows back, each over the windows that aren't in the
// snapshot, in the saved order, with the front one focused. One undo step.
static void restoreSnapshot() {
    if (g_snapshot.empty()) {
        LOG("Snapshot: none taken yet");
        NSBeep();
        return;
    }
    uint64_t start = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    std::vector<WindowState> targets = snapshotTargets(g_snapshot);
    if (targets.empty()) {
        LOG("Snapshot: none of its windows are open");
        NSBeep();
        return;
    }
    std::vector<Window> windows;
    for (const auto& t : targets) windows.push_back(t.window);
    pushUndo(windows);
    restoreStep({targets, targets.front().window});
    LOG("Snapshot: placed %zu of %zu windows in %llu ms", targets.size(), g_snapshot.size(),
        (clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - start) / 1000000);
}

static const char *actionName(Action action) {
    for (const auto& entry : kActionNames) {
        if (entry.second == action) return entry.first.c_str();
    }
    return "none";
}

static void runAction(Action action) {
    LOG("Hotkey: %{public}s", actionName(action));

    switch (action) {
        case Action::ResizeLeft: place(Placement::Left); break;
        case Action::ResizeRight: place(Placement::Right); break;
        case Action::Fullscreen: place(Placement::Full); break;
        case Action::SplitSideBySide: split(false); break;
        case Action::SplitStacked: split(true); break;
        case Action::Hide: hide(); break;
        case Action::Unhide: unhide(); break;
        case Action::Undo: undo(); break;
        case Action::Redo: redo(); break;
        case Action::RestoreSnapshot: restoreSnapshot(); break;
        case Action::None: break;
    }
}

// ===============================
// Window picker
// ===============================
static bool g_pickerKeysReleased = false;  // all modifiers let go since the picker opened

// What switching to `target` changes: the window you're in, and `target` and
// the windows in front of it (which it moves above). If it's minimized, its
// app is hidden, or it's on another Space, only `target` and your window.
static std::vector<Window> windowsAffectedByPick(const Window& target) {
    std::vector<Window> result;
    Window current = currentWindow();
    if (current) result.push_back(current);
    if (!isAppHidden(target.pid) && !isWindowMinimized(target)) {
        std::vector<Window> inFront;
        bool found = false;
        for (const Window& w : onScreenWindowsFrontToBack(kMaxPickUndoWindows + 1)) {
            if (w == target) { found = true; break; }
            inFront.push_back(w);
        }
        if (found) result.insert(result.end(), inFront.begin(), inFront.end());
    }
    result.push_back(target);
    return result;
}

static void pickWindow(const Window& w) {
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:w.pid];
    LOG("Picker: bringing %{public}@ forward", app.localizedName);
    pushUndo(windowsAffectedByPick(w));
    bringToFront(w);
}

static int digitForKeycode(int keycode) {
    switch (keycode) {
        case 18: return 1; case 19: return 2; case 20: return 3;
        case 21: return 4; case 23: return 5; case 22: return 6;
        case 26: return 7; case 28: return 8; case 25: return 9;
        default: return 0;
    }
}

static bool pickerModifiersHeld(CGEventFlags flags) {
    return g_pickerEnabled && g_pickerModifiers && modifiersMatch(flags, g_pickerModifiers);
}

static bool pickerVisible() {
    return g_carousel.visible;
}

static void showPicker() {
    [g_carousel show];
}

static void hidePicker() {
    if (g_carousel.visible) [g_carousel hide];
}

// Chord + 1-9: the Nth most recently used window other than the current one.
static Window recentWindow(int number) {
    Window current = frontmostWindow();
    int n = 0;
    for (const Window& w : windowsFrontToBack(10)) {
        if (current && w == current) continue;
        if (++n == number) return w;
    }
    return Window();
}

// Carousel keys: arrows move, Tab/Shift+Tab also move between apps, Return
// switches, Esc closes. Returns false for keys the carousel doesn't use.
static bool carouselKey(int keycode, CGEventFlags flags, bool autorepeat) {
    switch (keycode) {
        case 123: [g_carousel moveApp:-1]; return true;      // Left
        case 124: [g_carousel moveApp:+1]; return true;      // Right
        case 126: [g_carousel moveWindow:-1]; return true;   // Up
        case 125: [g_carousel moveWindow:+1]; return true;   // Down
        case 48:  [g_carousel moveApp:(flags & kCGEventFlagMaskShift) ? -1 : +1]; return true;  // Tab
        case 36: case 76:                                    // Return, keypad Enter
            if (!autorepeat) [g_carousel confirm];
            return true;
        case 53: [g_carousel hide]; return true;             // Esc
        default: return false;
    }
}

// The picker opens as soon as the chord is pressed and stays open after it's
// released. Once everything has been let go, pressing your shortcut modifiers
// (e.g. Ctrl+Opt) again closes it; so does Esc or clicking outside it.
// Modifier chord shortcuts run when everything is let go, and only if no key
// or click came in between (so Ctrl+Opt+Shift+K in another app doesn't count).
static CGEventFlags g_chordHeld = 0;   // every modifier held since they were last all up
static bool g_chordInterrupted = false;

static void chordModifiersChanged(CGEventFlags flags) {
    if (flags & kModifierMask) {
        g_chordHeld |= flags & (kModifierMask | kShiftSides);
        return;
    }
    CGEventFlags chord = g_chordHeld;
    bool interrupted = g_chordInterrupted;
    g_chordHeld = 0;
    g_chordInterrupted = false;
    if (!chord) return;
    if (!interrupted) {
        for (const auto& entry : g_keybindings) {
            const Keybinding& kb = entry.second;
            if (kb.enabled && kb.keycode < 0 && modifiersMatch(chord, kb.modifiers)) {
                Action action = entry.first;
                dispatch_async(dispatch_get_main_queue(), ^{ runAction(action); });
                return;
            }
        }
    }
    if (__builtin_popcountll(chord & kModifierMask) >= 2) {
        LOG("Chord let go: 0x%llx, %{public}s", (unsigned long long)chord,
            interrupted ? "a key or click came in between" : "no shortcut uses it");
    }
}

static void modifiersChanged(CGEventFlags flags) {
    CGEventFlags mods = flags & kModifierMask;
    chordModifiersChanged(flags);

    if (!pickerVisible()) {
        if (pickerModifiersHeld(flags)) {
            showPicker();
            g_pickerKeysReleased = false;
        }
        return;
    }

    if (mods == 0) {
        g_pickerKeysReleased = true;
        return;
    }
    CGEventFlags closeMods = g_keybindings[Action::ResizeLeft].modifiers;
    if (g_pickerKeysReleased && closeMods && (mods & closeMods) == closeMods) {
        hidePicker();
    }
}

// ===============================
// Keyboard event tap
// ===============================
static CFMachPortRef g_eventTap = nullptr;
static bool g_paused = false;  // hotkeys pass through while the settings panel records one

static CGEventRef eventCallback(CGEventTapProxy, CGEventType type, CGEventRef event, void *) {
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        NSLog(@"Event tap was disabled, re-enabling");
        if (g_eventTap) CGEventTapEnable(g_eventTap, true);
        return event;
    }
    if (g_paused) return event;

    if (type == kCGEventFlagsChanged) {
        modifiersChanged(CGEventGetFlags(event));
        return event;
    }
    if (type == kCGEventLeftMouseDown || type == kCGEventRightMouseDown) {
        g_chordInterrupted = true;
        // Clicking anywhere outside the picker closes it.
        CGPoint location = CGEventGetLocation(event);
        if (g_carousel.visible && ![g_carousel containsGlobalPoint:location]) [g_carousel hide];
        return event;
    }
    if (type != kCGEventKeyDown) return event;
    g_chordInterrupted = true;

    int keycode = (int)CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);
    CGEventFlags flags = CGEventGetFlags(event);
    bool autorepeat = CGEventGetIntegerValueField(event, kCGKeyboardEventAutorepeat) != 0;

    // While the carousel is open its keys win, even over a hotkey that uses
    // the same arrow (you may still be holding the modifiers).
    if (g_carousel.visible && carouselKey(keycode, flags, autorepeat)) return nullptr;

    Action action = matchAction(keycode, flags);
    if (action != Action::None) {
        hidePicker();
        // Holding the keys down shouldn't repeat the action.
        if (!autorepeat) {
            dispatch_async(dispatch_get_main_queue(), ^{ runAction(action); });
        }
        return nullptr;  // swallow the hotkey so the frontmost app doesn't also get it
    }

    // Window picker chord + 1-9: straight to the Nth most recent other window.
    int digit = digitForKeycode(keycode);
    if (digit && pickerModifiersHeld(flags)) {
        if (!autorepeat) {
            Window target = recentWindow(digit);
            if (target) {
                hidePicker();
                dispatch_async(dispatch_get_main_queue(), ^{ pickWindow(target); });
            } else {
                NSBeep();  // no window with that number
            }
        }
        return nullptr;
    }

    if (pickerVisible()) {
        // Esc closes it. Any other key (e.g. another app's Ctrl+Opt+Cmd
        // shortcut, or just typing) closes it and goes through as normal.
        hidePicker();
        if (keycode == 53) return nullptr;
    }
    return event;
}

// ===============================
// Service
// ===============================
@interface WindowResizerService : NSObject
- (void)start;
@end

@implementation WindowResizerService {
    BOOL _promptedForAccessibility;
}

- (void)start {
    setAccessibilityTimeout(1.0);  // an unresponsive app can't stall us for long
    g_carousel = [[WindowCarousel alloc] init];
    g_carousel.onPick = ^(const Window& w) { pickWindow(w); };
    loadKeybindings();
    startConfigWatcher();

    NSWorkspace *workspace = [NSWorkspace sharedWorkspace];
    [workspace.notificationCenter addObserver:self
                                     selector:@selector(applicationDidActivate:)
                                         name:NSWorkspaceDidActivateApplicationNotification
                                       object:nil];

    [self waitForAccessibilityThenStart];
}

// Prompts once, then polls until permission is granted and the event tap can
// be created. The settings panel works meanwhile.
- (void)waitForAccessibilityThenStart {
    if (!AXIsProcessTrusted()) {
        if (!_promptedForAccessibility) {
            _promptedForAccessibility = YES;
            NSLog(@"Waiting for Accessibility permission (System Settings > Privacy & Security > Accessibility > WindowResizer)");
            NSDictionary *options = @{(__bridge NSString *)kAXTrustedCheckOptionPrompt: @YES};
            AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options);
        }
        [self performSelector:@selector(waitForAccessibilityThenStart) withObject:nil afterDelay:2.0];
        return;
    }

    g_eventTap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault,
                                  CGEventMaskBit(kCGEventKeyDown) | CGEventMaskBit(kCGEventFlagsChanged) |
                                      CGEventMaskBit(kCGEventLeftMouseDown) | CGEventMaskBit(kCGEventRightMouseDown),
                                  eventCallback, nullptr);
    if (!g_eventTap) {
        NSLog(@"Could not create event tap yet, retrying");
        [self performSelector:@selector(waitForAccessibilityThenStart) withObject:nil afterDelay:2.0];
        return;
    }

    CFRunLoopSourceRef source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, g_eventTap, 0);
    CFRunLoopAddSource(CFRunLoopGetMain(), source, kCFRunLoopCommonModes);
    CFRelease(source);
    CGEventTapEnable(g_eventTap, true);

    NSRunningApplication *front = [[NSWorkspace sharedWorkspace] frontmostApplication];
    if (front) {
        noteFocusedWindow(focusedWindowOfApp(front.processIdentifier));
        observeApp(front.processIdentifier);
    }
    NSLog(@"WindowResizer started, listening for shortcuts");
}

- (void)applicationDidActivate:(NSNotification *)notification {
    NSRunningApplication *app = notification.userInfo[NSWorkspaceApplicationKey];
    if (!app) return;
    noteFocusedWindow(focusedWindowOfApp(app.processIdentifier));
    observeApp(app.processIdentifier);
}

@end

static WindowResizerService *g_service = nil;

void WindowResizerServiceStart(void) {
    if (g_service) return;
    g_service = [[WindowResizerService alloc] init];
    [g_service start];
}

void WindowResizerServiceSetPaused(bool paused) {
    g_paused = paused;
    g_chordHeld = 0;  // the event tap doesn't see what happens meanwhile
    g_chordInterrupted = false;
}

char *WindowResizerServiceCaptureSnapshot(void) {
    if (!AXIsProcessTrusted()) return nullptr;
    NSString *json = captureSnapshotJSON();
    LOG("Snapshot: %{public}s", json ? "taken" : "no windows on screen");
    return json ? strdup(json.UTF8String) : nullptr;
}
