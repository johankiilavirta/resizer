// WindowResizerUnified.mm - the shortcut handling: global hotkeys, focus tracking,
// window actions, window picker. Started by the app (WindowResizerApp.swift)
// through WindowResizerService.h.
//
// Input: shortcuts are system hotkeys (RegisterEventHotKey), so typing never
// reaches this process; modifier chords are watched with a passive monitor; an
// event tap (which every key would pass through) exists only while the picker
// is open.
// Threading: everything runs on the main thread, so the shared state below
// needs no locking.
#import <Cocoa/Cocoa.h>
#import <Carbon/Carbon.h>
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

// ===============================
// Actions & keybindings
// ===============================
enum class Action { None, ResizeLeft, ResizeRight, SplitSideBySide, SplitStacked, Hide, Unhide, HideAll, Fullscreen, Undo, Redo, RestoreSnapshot };

struct Keybinding {
    int keycode;  // -1: a modifier chord, run when the modifiers are let go
    CGEventFlags modifiers;
    bool enabled = true;  // "enabled": false in the config turns the shortcut off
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

// Each action: its name in config.json and its default shortcut.
static const CGEventFlags kCtrlCmd = kCGEventFlagMaskControl | kCGEventFlagMaskCommand;
static const struct { const char *name; Action action; Keybinding key; } kActions[] = {
    {"resizeLeft", Action::ResizeLeft, {123, kCtrlCmd}},          // Left arrow
    {"resizeRight", Action::ResizeRight, {124, kCtrlCmd}},        // Right arrow
    {"splitSideBySide", Action::SplitSideBySide, {44, kCtrlCmd}}, // /
    {"splitStacked", Action::SplitStacked, {27, kCtrlCmd}},       // -
    {"hide", Action::Hide, {125, kCtrlCmd}},                      // Down arrow
    {"unhide", Action::Unhide, {126, kCtrlCmd}},                  // Up arrow
    {"hideAll", Action::HideAll, {6, kCGEventFlagMaskControl | kCGEventFlagMaskAlternate}},  // Z
    {"fullscreen", Action::Fullscreen, {36, kCtrlCmd}},           // Return
    {"undo", Action::Undo, {43, kCtrlCmd}},                       // , (the < key, no Shift)
    {"redo", Action::Redo, {47, kCtrlCmd}},                       // . (the > key)
    {"restoreSnapshot", Action::RestoreSnapshot,
     {-1, kCGEventFlagMaskControl | kCGEventFlagMaskAlternate | kCGEventFlagMaskShift | kLeftShift}},
};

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
    const CGEventFlags ctrl = kCGEventFlagMaskControl, opt = kCGEventFlagMaskAlternate, cmd = kCGEventFlagMaskCommand,
                       shift = kCGEventFlagMaskShift;
    NSDictionary<NSString *, NSNumber *> *names = @{@"control": @(ctrl), @"ctrl": @(ctrl), @"option": @(opt), @"alt": @(opt),
        @"command": @(cmd), @"cmd": @(cmd), @"shift": @(shift), @"leftshift": @(shift | kLeftShift), @"rightshift": @(shift | kRightShift)};
    CGEventFlags flags = 0;
    for (id m in mods) flags |= [m isKindOfClass:[NSString class]] ? names[[m lowercaseString]].unsignedLongLongValue : 0;
    return flags;
}

static NSString *configDirectory() {
    return [NSHomeDirectory() stringByAppendingPathComponent:@".config/windowresizer"];
}

static NSString *configPath() {
    return [configDirectory() stringByAppendingPathComponent:@"config.json"];
}

static void registerHotKeys();

static void loadKeybindings() {
    std::map<Action, Keybinding> bindings;
    for (const auto& a : kActions) bindings[a.action] = a.key;
    bool pickerEnabled = true;
    CGEventFlags pickerModifiers = kDefaultPickerModifiers;
    Snapshot snapshot;

    NSData *data = [NSData dataWithContentsOfFile:configPath()];
    NSDictionary *root = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if ([root isKindOfClass:[NSDictionary class]]) {
        NSDictionary *picker = root[@"windowPicker"];
        if ([picker isKindOfClass:[NSDictionary class]]) {
            if ([picker[@"enabled"] isKindOfClass:[NSNumber class]]) pickerEnabled = [picker[@"enabled"] boolValue];
            if ([picker[@"modifiers"] isKindOfClass:[NSArray class]]) pickerModifiers = parseModifierList(picker[@"modifiers"]);
        }
        NSArray *snapshots = root[@"snapshots"];
        if ([snapshots isKindOfClass:[NSArray class]] && [snapshots.firstObject isKindOfClass:[NSDictionary class]]) {
            snapshot = parseSnapshot(((NSDictionary *)snapshots.firstObject)[@"windows"]);
        }
        NSDictionary *keys = root[@"keybindings"];
        for (const auto& a : kActions) {
            NSDictionary *b = [keys isKindOfClass:[NSDictionary class]] ? keys[@(a.name)] : nil;
            if (![b isKindOfClass:[NSDictionary class]]) continue;
            NSNumber *keycode = b[@"keycode"], *enabled = b[@"enabled"];
            NSArray *mods = b[@"modifiers"];
            if (![keycode isKindOfClass:[NSNumber class]] || ![mods isKindOfClass:[NSArray class]]) continue;
            bool on = ![enabled isKindOfClass:[NSNumber class]] || enabled.boolValue;
            bindings[a.action] = {keycode.intValue, parseModifierList(mods), on};
        }
    } else if (data) {
        LOG("Config: can't read config.json, using defaults");
    }

    g_keybindings = bindings;
    g_pickerEnabled = pickerEnabled;
    g_pickerModifiers = pickerModifiers ? pickerModifiers : kDefaultPickerModifiers;
    g_snapshot = snapshot;
    requestScreenCaptureIfNeeded();
    LOG("Config loaded: picker %{public}s, snapshot of %zu windows", g_pickerEnabled ? "on" : "off", g_snapshot.size());
    registerHotKeys();
}

// Watch the config *directory* with FSEvents so in-place writes, atomic
// replaces (rename over the file) and first-time creation are all picked up.
static FSEventStreamRef g_configStream = nullptr;

static void configChanged(ConstFSEventStreamRef, void *, size_t, void *paths, const FSEventStreamEventFlags[],
                          const FSEventStreamEventId[]) {
    for (NSString *path in (__bridge NSArray *)paths) {
        if ([path.lastPathComponent isEqualToString:@"config.json"]) return loadKeybindings();
    }
}

static void startConfigWatcher() {
    [NSFileManager.defaultManager createDirectoryAtPath:configDirectory() withIntermediateDirectories:YES attributes:nil error:nil];
    g_configStream = FSEventStreamCreate(nullptr, configChanged, nullptr, (__bridge CFArrayRef) @[configDirectory()],
        kFSEventStreamEventIdSinceNow, 0.2, kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes);
    if (!g_configStream) return LOG("Config: can't watch %{public}@", configDirectory());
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
static const size_t kMaxHideAll = 60;

// One undo/redo step: how the windows an action touched were, and which
// window you were in.
struct HistoryStep {
    std::vector<WindowState> windows;  // front to back, as they were stacked
    Window focused;
};

static std::deque<Window> g_recentWindows;  // most recently focused first, no duplicates
static std::deque<HistoryStep> g_undo;      // most recent first
static std::deque<HistoryStep> g_redo;      // most recent first; cleared by any new action
static std::vector<Window> g_lastSplit;     // {first, second} from the last split
static HistoryStep g_lastHide;              // how things were before the last hide, for unhide

static bool isFinder(pid_t pid) {
    return [runningApp(pid).bundleIdentifier isEqualToString:@"com.apple.finder"];
}

static void noteFocusedWindow(const Window& w) {
    if (!w || w.pid == getpid()) return;  // not our settings panel
    g_recentWindows.erase(std::remove(g_recentWindows.begin(), g_recentWindows.end(), w), g_recentWindows.end());
    g_recentWindows.push_front(w);
    if (g_recentWindows.size() > kMaxRecentWindows) g_recentWindows.pop_back();
}

static void pruneRecentWindows() {
    g_recentWindows.erase(std::remove_if(g_recentWindows.begin(), g_recentWindows.end(),
                                         [](const Window& w) { return !isWindowAlive(w); }), g_recentWindows.end());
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
    if (err != kAXErrorSuccess) return CFRelease(observer);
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
    std::vector<std::pair<long, WindowState>> ranked;
    for (const auto& s : states) {
        ranked.push_back({std::find(order.begin(), order.end(), windowNumber(s.window)) - order.begin(), s});
    }
    std::stable_sort(ranked.begin(), ranked.end(), [](const auto& a, const auto& b) { return a.first < b.first; });
    for (size_t i = 0; i < states.size(); i++) states[i] = ranked[i].second;
}

static HistoryStep captureStep(const std::vector<Window>& windows) {
    HistoryStep step;
    for (const auto& w : windows) {
        bool seen = std::any_of(step.windows.begin(), step.windows.end(), [&](const auto& s) { return s.window == w; });
        WindowState s;
        if (!seen && getWindowState(w, s)) step.windows.push_back(s);
    }
    sortFrontToBack(step.windows);
    step.focused = frontmostWindow();
    return step;
}

static void pushBounded(std::deque<HistoryStep>& stack, const HistoryStep& step) {
    if (step.windows.empty()) return;
    stack.push_front(step);
    if (stack.size() > kMaxUndo) stack.pop_back();
}

// Called by every action before it changes anything. Returns the saved step.
static HistoryStep pushUndo(const std::vector<Window>& windows) {
    HistoryStep step = captureStep(windows);
    pushBounded(g_undo, step);
    g_redo.clear();  // a new action starts a new history branch
    return step;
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
    Window w = frontmostWindow();
    if (!w) return;
    pushUndo({w});
    placeWindow(w, p);
}

// The window you're in and the one you were in before it, each on half the
// screen: side by side, or stacked (top / bottom). Whichever is already further
// left (or higher up) goes first; if the two are already split that way, they
// swap. The window you're in stays on top.
static void split(bool stacked) {
    Window current = frontmostWindow();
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

// Up undoes Down: bring back what the last hide hid, as it was, if those apps
// are still hidden.
static void unhide() {
    HistoryStep hidden;
    std::swap(hidden, g_lastHide);
    std::vector<Window> windows;
    bool anyStillHidden = false;
    for (const auto& s : hidden.windows) {
        if (!isWindowAlive(s.window)) continue;
        windows.push_back(s.window);
        anyStillHidden = anyStillHidden || isAppHidden(s.window.pid);
    }
    if (!anyStillHidden) {
        LOG("Unhide: nothing hidden by the last hide");
        NSBeep();
        return;
    }
    pushUndo(windows);
    restoreStep(hidden);
}

static void hide() {
    Window current = frontmostWindow();
    if (!current) return;

    // Hide the split pair only if you're in one of its windows and haven't
    // since made that window fill the screen; otherwise just the current app.
    std::vector<Window> targets = {current};
    if (std::find(g_lastSplit.begin(), g_lastSplit.end(), current) != g_lastSplit.end() && !windowFillsScreen(current)) {
        targets.clear();
        std::copy_if(g_lastSplit.begin(), g_lastSplit.end(), std::back_inserter(targets), isWindowAlive);
    }

    std::vector<Window> toHide;
    std::set<pid_t> pids;
    for (const auto& w : targets) {
        if (isFinder(w.pid) || pids.count(w.pid)) continue;
        pids.insert(w.pid);
        toHide.push_back(w);
    }
    if (toHide.empty()) return;

    g_lastHide = pushUndo(toHide);
    for (const auto& w : toHide) hideApp(w.pid);
}

// Clear the screen: hide every app with a window you can see (this Space, all
// displays). Hiding is instant; minimizing would play the Dock's animation for
// every window, going and coming back. Finder's windows are minimized instead:
// with everything else hidden macOS brings Finder forward, which unhides it.
// Undo, or Unhide, brings it all back.
static void hideAll() {
    std::vector<Window> windows = onScreenWindowsFrontToBack(kMaxHideAll);
    if (windows.empty()) return;
    g_lastHide = pushUndo(windows);
    std::set<pid_t> hidden;
    for (const Window& w : windows) {
        if (isFinder(w.pid)) minimizeWindow(w);
        else if (hidden.insert(w.pid).second) hideApp(w.pid);
    }
}

// Move one step from `from` to `to`: remember how the windows are now (so
// the step can be reversed), then put them back as they were. Steps whose
// windows have all been closed are skipped.
static void moveInHistory(std::deque<HistoryStep>& from, std::deque<HistoryStep>& to) {
    if (from.empty()) LOG("History: nothing to go back to (a new action clears redo; a restart clears both)");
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

// Put the saved windows back, each over the windows that aren't in the
// snapshot, in the saved order, with the front one focused. One undo step.
static void restoreSnapshot() {
    if (g_snapshot.empty()) {
        LOG("Snapshot: none taken yet");
        NSBeep();
        return;
    }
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
    LOG("Snapshot: placed %zu of %zu windows", targets.size(), g_snapshot.size());
}

static void runAction(Action action) {
    for (const auto& a : kActions) {
        if (a.action == action) LOG("Hotkey: %{public}s", a.name);
    }

    switch (action) {
        case Action::ResizeLeft: place(Placement::Left); break;
        case Action::ResizeRight: place(Placement::Right); break;
        case Action::Fullscreen: place(Placement::Full); break;
        case Action::SplitSideBySide: split(false); break;
        case Action::SplitStacked: split(true); break;
        case Action::Hide: hide(); break;
        case Action::Unhide: unhide(); break;
        case Action::HideAll: hideAll(); break;
        case Action::Undo: moveInHistory(g_undo, g_redo); break;
        case Action::Redo: moveInHistory(g_redo, g_undo); break;
        case Action::RestoreSnapshot: restoreSnapshot(); break;
        case Action::None: break;
    }
}

// ===============================
// Window picker
// ===============================
static bool g_pickerKeysReleased = false;  // all modifiers let go since the picker opened
static bool g_pickerClosedByChord = false; // closed with the modifiers, which are still down

// What switching to `target` changes: the window you're in, and `target` and
// the windows in front of it (which it moves above). If it's minimized, its
// app is hidden, or it's on another Space, only `target` and your window.
static std::vector<Window> windowsAffectedByPick(const Window& target) {
    std::vector<Window> result = {frontmostWindow()};
    if (!isAppHidden(target.pid) && !isWindowMinimized(target)) {
        std::vector<Window> list = onScreenWindowsFrontToBack(kMaxPickUndoWindows + 1);
        auto it = std::find(list.begin(), list.end(), target);
        if (it != list.end()) result.insert(result.end(), list.begin(), it);
    }
    result.push_back(target);
    return result;  // an empty current window is skipped by captureStep
}

// Brings them up in order, each above the one before, so the last ends up in
// front and focused. One undo step for all of them, and each counts as used,
// in that order, for switching back.
static void pickWindows(const std::vector<Window>& targets) {
    std::vector<Window> affected;
    for (const Window& t : targets) {
        std::vector<Window> more = windowsAffectedByPick(t);
        affected.insert(affected.end(), more.begin(), more.end());
    }
    pushUndo(affected);  // which drops the repeats
    for (size_t i = 0; i < targets.size(); i++) {
        LOG("Picker: bringing %{public}@ forward", runningApp(targets[i].pid).localizedName);
        // An app comes to the front a moment after it's asked to: wait until
        // this window is on top (so the next lands above it), asking again if
        // something else ended up there.
        bringToFront(targets[i]);
        if (!waitUntilOnTop(targets[i])) {
            focusWindow(targets[i]);
            waitUntilOnTop(targets[i]);
        }
        noteFocusedWindow(targets[i]);
    }
}

static bool pickerModifiersHeld(CGEventFlags flags) {
    return g_pickerEnabled && g_pickerModifiers && modifiersMatch(flags, g_pickerModifiers);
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

// ===============================
// Hotkeys
// ===============================
// Registered with the system: it matches the keys and only tells us about a
// hit, so ordinary typing never reaches this process. Unregistered while the
// settings panel records a shortcut, so the keys reach the panel.
static bool g_paused = false;
static std::vector<EventHotKeyRef> g_hotKeys;
static const int kDigitKeycodes[9] = {18, 19, 20, 21, 23, 22, 26, 28, 25};  // 1-9
static const UInt32 kDigitHotKey = 100;  // IDs above this are picker chord + digit; below, an Action

static OSStatus hotKeyPressed(EventHandlerCallRef, EventRef event, void *) {
    EventHotKeyID id;
    GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, nullptr, sizeof id, nullptr, &id);
    [g_carousel hide];
    if (id.id <= kDigitHotKey) {
        runAction((Action)id.id);
    } else if (Window target = recentWindow((int)(id.id - kDigitHotKey))) {
        pickWindows({target});
    } else {
        NSBeep();  // no window with that number
    }
    return noErr;
}

static void registerHotKeys() {
    static bool handlerInstalled = false;
    if (!handlerInstalled) {
        EventTypeSpec spec = {kEventClassKeyboard, kEventHotKeyPressed};
        InstallApplicationEventHandler(hotKeyPressed, 1, &spec, nullptr, nullptr);
        handlerInstalled = true;
    }
    for (EventHotKeyRef ref : g_hotKeys) UnregisterEventHotKey(ref);
    g_hotKeys.clear();
    if (g_paused) return;

    auto add = [](int keycode, CGEventFlags flags, UInt32 id) {
        UInt32 mods = (flags & kCGEventFlagMaskControl ? controlKey : 0) | (flags & kCGEventFlagMaskAlternate ? optionKey : 0) |
                      (flags & kCGEventFlagMaskCommand ? cmdKey : 0) | (flags & kCGEventFlagMaskShift ? shiftKey : 0);
        EventHotKeyRef ref = nullptr;
        if (RegisterEventHotKey(keycode, mods, {'WRsz', id}, GetApplicationEventTarget(), 0, &ref) == noErr) {
            g_hotKeys.push_back(ref);
        } else {
            LOG("Hotkey: keycode %d with modifiers 0x%llx is taken by another app", keycode, (unsigned long long)flags);
        }
    };
    for (const auto& [action, kb] : g_keybindings) {
        if (kb.enabled && kb.keycode >= 0) add(kb.keycode, kb.modifiers, (UInt32)action);
    }
    if (g_pickerEnabled) {
        for (UInt32 d = 1; d <= 9; d++) add(kDigitKeycodes[d - 1], g_pickerModifiers, kDigitHotKey + d);
    }
}

// ===============================
// Picker keys: an event tap only while it's open
// ===============================
static CFMachPortRef g_pickerTap = nullptr;

// Arrows move, Tab/Shift+Tab also move between apps, Space marks, Return
// switches, Esc closes. Returns false for keys the carousel doesn't use.
static bool carouselKey(int keycode, CGEventFlags flags, bool autorepeat) {
    switch (keycode) {
        case 123: [g_carousel moveApp:-1]; return true;      // Left
        case 124: [g_carousel moveApp:+1]; return true;      // Right
        case 126: [g_carousel moveWindow:-1]; return true;   // Up
        case 125: [g_carousel moveWindow:+1]; return true;   // Down
        case 48:  [g_carousel moveApp:(flags & kCGEventFlagMaskShift) ? -1 : +1]; return true;  // Tab
        case 49:                                             // Space
            if (!autorepeat) [g_carousel toggleMark];
            return true;
        case 36: case 76:                                    // Return, keypad Enter
            if (!autorepeat) [g_carousel confirm];
            return true;
        case 53: [g_carousel hide]; return true;             // Esc
        default: return false;
    }
}

static CGEventRef pickerTapCallback(CGEventTapProxy, CGEventType type, CGEventRef event, void *) {
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        if (g_pickerTap) CGEventTapEnable(g_pickerTap, true);
        return event;
    }
    if (!g_carousel.visible) return event;
    if (type == kCGEventKeyDown) {
        CGEventFlags flags = CGEventGetFlags(event);
        bool autorepeat = CGEventGetIntegerValueField(event, kCGKeyboardEventAutorepeat) != 0;
        if (carouselKey((int)CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode), flags, autorepeat)) return nullptr;
        [g_carousel hide];  // any other key closes it and goes through as normal
    } else if (![g_carousel containsGlobalPoint:CGEventGetLocation(event)]) {
        [g_carousel hide];  // a click outside closes it
    }
    return event;
}

static void pickerVisibilityChanged(BOOL visible) {
    if (visible && !g_pickerTap) {
        g_pickerTap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault,
                                       CGEventMaskBit(kCGEventKeyDown) | CGEventMaskBit(kCGEventLeftMouseDown) |
                                           CGEventMaskBit(kCGEventRightMouseDown),
                                       pickerTapCallback, nullptr);
        if (!g_pickerTap) return;
        CFRunLoopSourceRef source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, g_pickerTap, 0);
        CFRunLoopAddSource(CFRunLoopGetMain(), source, kCFRunLoopCommonModes);
        CFRelease(source);
    } else if (!visible && g_pickerTap) {
        // Possibly from inside the tap's own callback: let that return first.
        CFMachPortRef tap = g_pickerTap;
        g_pickerTap = nullptr;
        CGEventTapEnable(tap, false);
        dispatch_async(dispatch_get_main_queue(), ^{
            CFMachPortInvalidate(tap);
            CFRelease(tap);
        });
    }
}

// ===============================
// Modifier chords
// ===============================
// The picker opens as soon as its chord is pressed and stays open after it's
// released. Once everything has been let go, pressing your shortcut modifiers
// (e.g. Ctrl+Opt) again closes it; so does Esc or clicking outside it.
// Chord shortcuts (the snapshot) run when everything is let go, and only if no
// key or click came in between (so Ctrl+Opt+Shift+K in another app doesn't
// count). The system remembers when the last key or click was, so we don't
// need to watch them.
static CGEventFlags g_chordHeld = 0;  // every modifier held since they were last all up
static double g_chordStart = 0;       // when the first of them went down (event time, seconds of uptime)

static bool happenedSince(CGEventType type, double time) {
    return NSProcessInfo.processInfo.systemUptime -
               CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateHIDSystemState, type) > time;
}

static void chordModifiersChanged(CGEventFlags flags, double time) {
    if (flags & kModifierMask) {
        if (!g_chordHeld) g_chordStart = time;
        g_chordHeld |= flags & (kModifierMask | kShiftSides);
        return;
    }
    CGEventFlags chord = g_chordHeld;
    g_chordHeld = 0;
    if (!chord) return;
    bool interrupted = happenedSince(kCGEventKeyDown, g_chordStart) || happenedSince(kCGEventLeftMouseDown, g_chordStart) ||
                       happenedSince(kCGEventRightMouseDown, g_chordStart);
    if (!interrupted) {
        for (const auto& [action, kb] : g_keybindings) {
            if (kb.enabled && kb.keycode < 0 && modifiersMatch(chord, kb.modifiers)) {
                runAction(action);
                return;
            }
        }
    }
    // Debug level: not stored unless streamed (log stream --level debug), since
    // every Ctrl+Opt+key shortcut also lets go of a Ctrl+Opt chord.
    os_log_debug(serviceLog(), "Chord let go: 0x%llx, %{public}s", (unsigned long long)chord,
                 interrupted ? "a key or click came in between" : "no shortcut uses it");
}

static void modifiersChanged(NSEvent *event) {
    if (g_paused) return;
    CGEventFlags flags = (CGEventFlags)event.modifierFlags, mods = flags & kModifierMask;
    chordModifiersChanged(flags, event.timestamp);

    if (!g_carousel.visible) {
        // Closed with the chord: it stays closed until you let go, or finishing
        // the chord would open it again.
        if (mods == 0) g_pickerClosedByChord = false;
        if (pickerModifiersHeld(flags) && !g_pickerClosedByChord) {
            [g_carousel show];
            g_pickerKeysReleased = false;
        }
        return;
    }

    if (mods == 0) {
        g_pickerKeysReleased = true;
        return;
    }
    // Once you've let go, the picker's chord again closes it, like Esc; so do
    // the resize modifiers (often the first part of the chord).
    CGEventFlags closeMods = g_keybindings[Action::ResizeLeft].modifiers;
    if (g_pickerKeysReleased && (pickerModifiersHeld(flags) || (closeMods && (mods & closeMods) == closeMods))) {
        [g_carousel hide];
        g_pickerClosedByChord = true;
    }
}

// ===============================
// Service
// ===============================
static void followApp(pid_t pid) {
    noteFocusedWindow(focusedWindowOfApp(pid));
    observeApp(pid);
}

// Prompts once, then retries every 2 seconds until Accessibility is granted
// (needed to watch modifier keys and move windows). The settings panel works
// meanwhile.
static void startWhenTrusted() {
    static bool prompted = false;
    if (!AXIsProcessTrusted()) {
        if (!prompted) {
            prompted = true;
            LOG("Waiting for Accessibility permission (System Settings > Privacy & Security > Accessibility)");
            AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef) @{(__bridge NSString *)kAXTrustedCheckOptionPrompt: @YES});
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ startWhenTrusted(); });
        return;
    }

    // Passive: we get a copy of each modifier change, after the fact, and never
    // hold up the event. Local too, for when the settings panel is in front.
    [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskFlagsChanged
                                           handler:^(NSEvent *e) { modifiersChanged(e); }];
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskFlagsChanged handler:^NSEvent *(NSEvent *e) {
        modifiersChanged(e);
        return e;
    }];

    if (NSRunningApplication *front = [[NSWorkspace sharedWorkspace] frontmostApplication]) {
        followApp(front.processIdentifier);
    }
    NSLog(@"WindowResizer started, listening for shortcuts");
}

void WindowResizerServiceStart(void) {
    static bool started = false;
    if (started) return;
    started = true;

    AXUIElementRef systemWide = AXUIElementCreateSystemWide();
    AXUIElementSetMessagingTimeout(systemWide, 1.0);  // an unresponsive app can't stall us for long
    CFRelease(systemWide);
    g_carousel = [[WindowCarousel alloc] init];
    g_carousel.onPick = ^(const std::vector<Window>& windows) { pickWindows(windows); };
    g_carousel.onVisibilityChange = ^(BOOL visible) { pickerVisibilityChanged(visible); };
    loadKeybindings();
    startConfigWatcher();
    [[NSWorkspace sharedWorkspace].notificationCenter addObserverForName:NSWorkspaceDidActivateApplicationNotification
                                                                  object:nil
                                                                   queue:NSOperationQueue.mainQueue
                                                              usingBlock:^(NSNotification *note) {
        NSRunningApplication *app = note.userInfo[NSWorkspaceApplicationKey];
        if (app) followApp(app.processIdentifier);
    }];
    startWhenTrusted();
}

void WindowResizerServiceSetPaused(bool paused) {
    if (paused == g_paused) return;
    g_paused = paused;
    g_chordHeld = 0;
    registerHotKeys();
}

char *WindowResizerServiceCaptureSnapshot(void) {
    if (!AXIsProcessTrusted()) return nullptr;
    NSString *json = captureSnapshotJSON();
    LOG("Snapshot: %{public}s", json ? "taken" : "no windows on screen");
    return json ? strdup(json.UTF8String) : nullptr;
}
