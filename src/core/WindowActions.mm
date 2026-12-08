#import <Cocoa/Cocoa.h>
#include <algorithm>
#include <deque>
#include <set>
#include <unistd.h>
#include <os/log.h>
#include "WindowActions.h"

static constexpr size_t kMaxRecentWindows = 10;
static constexpr size_t kMaxUndoSteps = 20;
static constexpr size_t kMaxPickUndoWindows = 12;
static constexpr size_t kMaxHideAllWindows = 60;

static os_log_t actionsLog() {
    static os_log_t log = os_log_create("com.windowresizer.app", "actions");
    return log;
}

struct HistoryStep {
    std::vector<WindowState> windows;
    Window focused;
};

static std::deque<Window> g_recentWindows;
static std::deque<HistoryStep> g_undo;
static std::deque<HistoryStep> g_redo;
static std::vector<Window> g_lastSplit;
static HistoryStep g_lastHide;
static AXObserverRef g_observer = nullptr;

static bool isFinder(pid_t pid) {
    return [runningApp(pid).bundleIdentifier isEqualToString:@"com.apple.finder"];
}

static void noteFocusedWindow(const Window& w) {
    if (!w || w.pid == getpid()) return;
    g_recentWindows.erase(std::remove(g_recentWindows.begin(), g_recentWindows.end(), w), g_recentWindows.end());
    g_recentWindows.push_front(w);
    if (g_recentWindows.size() > kMaxRecentWindows) g_recentWindows.pop_back();
}

static void pruneRecentWindows() {
    g_recentWindows.erase(
        std::remove_if(g_recentWindows.begin(), g_recentWindows.end(), [](const Window& w) { return !isWindowAlive(w); }),
        g_recentWindows.end());
}

static void focusedWindowChanged(AXObserverRef, AXUIElementRef element, CFStringRef, void *) {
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
    if (!app) {
        CFRelease(observer);
        return;
    }
    AXError err = AXObserverAddNotification(observer, app, kAXFocusedWindowChangedNotification, nullptr);
    CFRelease(app);
    if (err != kAXErrorSuccess) {
        CFRelease(observer);
        return;
    }
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), kCFRunLoopDefaultMode);
    g_observer = observer;
}

void followApp(pid_t pid) {
    noteFocusedWindow(focusedWindowOfApp(pid));
    observeApp(pid);
}

static void sortFrontToBack(std::vector<WindowState>& states) {
    std::vector<CGWindowID> order = onScreenWindowIDs();
    std::vector<std::pair<long, WindowState>> ranked;
    for (const auto& s : states) {
        long rank = std::find(order.begin(), order.end(), windowNumber(s.window)) - order.begin();
        ranked.push_back({rank, s});
    }
    std::stable_sort(ranked.begin(), ranked.end(), [](const auto& a, const auto& b) { return a.first < b.first; });
    for (size_t i = 0; i < states.size(); i++) {
        states[i] = ranked[i].second;
    }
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
    if (stack.size() > kMaxUndoSteps) stack.pop_back();
}

static HistoryStep pushUndo(const std::vector<Window>& windows) {
    HistoryStep step = captureStep(windows);
    pushBounded(g_undo, step);
    g_redo.clear();
    return step;
}

static size_t restoreStep(const HistoryStep& step) {
    size_t restored = restoreWindowStates(step.windows);
    for (auto it = step.windows.rbegin(); it != step.windows.rend(); ++it) {
        if (!it->appHidden && !it->minimized && isWindowAlive(it->window)) {
            raiseWindow(it->window);
        }
    }
    const Window& f = step.focused;
    if (isWindowAlive(f) && !isAppHidden(f.pid) && !isWindowMinimized(f)) {
        focusWindow(f);
    }
    return restored;
}

static void place(Placement p) {
    Window w = frontmostWindow();
    if (!w) return;
    pushUndo({w});
    placeWindow(w, p);
}

static void split(bool stacked) {
    Window current = frontmostWindow();
    noteFocusedWindow(current);
    pruneRecentWindows();

    if (g_recentWindows.size() < 2) {
        place(Placement::Full);
        return;
    }

    Window a = g_recentWindows[0];
    Window b = g_recentWindows[1];
    Placement firstHalf = stacked ? Placement::Top : Placement::Left;
    Placement secondHalf = stacked ? Placement::Bottom : Placement::Right;

    CGRect fa, fb;
    bool alreadySplitAB = !isAppHidden(b.pid) && windowIsPlaced(a, firstHalf) && windowIsPlaced(b, secondHalf);
    bool alreadySplitBA = !isAppHidden(b.pid) && windowIsPlaced(b, firstHalf) && windowIsPlaced(a, secondHalf);
    bool bIsFirst = false;
    if (alreadySplitAB) {
        bIsFirst = true;
    } else if (!alreadySplitBA && getWindowFrame(a, fa) && getWindowFrame(b, fb)) {
        bIsFirst = stacked ? CGRectGetMidY(fa) > CGRectGetMidY(fb) : CGRectGetMidX(fa) > CGRectGetMidX(fb);
    }

    Window first = bIsFirst ? b : a;
    Window second = bIsFirst ? a : b;

    pushUndo({first, second});
    unhideApp(b.pid);
    placeWindow(first, firstHalf);
    placeWindow(second, secondHalf);
    raiseWindow(a);
    g_lastSplit = {first, second};
}

static void unhide() {
    HistoryStep hidden;
    std::swap(hidden, g_lastHide);
    std::vector<Window> windows;
    bool anyStillHidden = false;
    for (const auto& s : hidden.windows) {
        if (!isWindowAlive(s.window)) continue;
        windows.push_back(s.window);
        anyStillHidden = anyStillHidden || isAppHidden(s.window.pid) || (!s.minimized && isWindowMinimized(s.window));
    }
    if (!anyStillHidden) {
        os_log(actionsLog(), "Unhide: nothing hidden by the last hide");
        NSBeep();
        return;
    }
    pushUndo(windows);
    restoreStep(hidden);
}

static void hide() {
    Window current = frontmostWindow();
    if (!current) return;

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

static void hideAll() {
    std::vector<Window> windows = onScreenWindowsFrontToBack(kMaxHideAllWindows);
    if (windows.empty()) return;
    g_lastHide = pushUndo(windows);
    std::set<pid_t> hidden;
    for (const Window& w : windows) {
        // Minimize Finder windows instead of hiding: macOS immediately unhides Finder when no other app is visible.
        if (isFinder(w.pid)) {
            minimizeWindow(w);
        } else if (hidden.insert(w.pid).second) {
            hideApp(w.pid);
        }
    }
}

static void moveInHistory(std::deque<HistoryStep>& from, std::deque<HistoryStep>& to) {
    while (!from.empty()) {
        HistoryStep saved = from.front();
        from.pop_front();

        std::vector<Window> windows;
        for (const auto& s : saved.windows) {
            if (isWindowAlive(s.window)) windows.push_back(s.window);
        }
        if (windows.empty()) continue;

        pushBounded(to, captureStep(windows));
        size_t restored = restoreStep(saved);
        os_log(actionsLog(), "Restored %zu of %zu window(s)", restored, saved.windows.size());
        return;
    }
}

static void restoreSnapshot(const Snapshot& snapshot) {
    if (snapshot.empty()) {
        os_log(actionsLog(), "Snapshot: none taken yet");
        NSBeep();
        return;
    }
    std::vector<WindowState> targets = snapshotTargets(snapshot);
    if (targets.empty()) {
        os_log(actionsLog(), "Snapshot: none of its windows are open");
        NSBeep();
        return;
    }
    std::vector<Window> windows;
    for (const auto& t : targets) windows.push_back(t.window);
    pushUndo(windows);
    restoreStep({targets, targets.front().window});
    os_log(actionsLog(), "Snapshot: placed %zu of %zu windows", targets.size(), snapshot.size());
}

void runAction(Action action, const Snapshot& snapshot) {
    os_log(actionsLog(), "Action: %{public}s", actionName(action));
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
        case Action::RestoreSnapshot: restoreSnapshot(snapshot); break;
    }
}

static std::vector<Window> windowsAffectedByPick(const Window& target) {
    std::vector<Window> result = {frontmostWindow()};
    if (!isAppHidden(target.pid) && !isWindowMinimized(target)) {
        std::vector<Window> list = onScreenWindowsFrontToBack(kMaxPickUndoWindows + 1);
        auto it = std::find(list.begin(), list.end(), target);
        if (it != list.end()) result.insert(result.end(), list.begin(), it);
    }
    result.push_back(target);
    return result;
}

void pickWindows(const std::vector<Window>& targets) {
    std::vector<Window> affected;
    for (const Window& t : targets) {
        std::vector<Window> more = windowsAffectedByPick(t);
        affected.insert(affected.end(), more.begin(), more.end());
    }
    pushUndo(affected);
    for (const Window& target : targets) {
        os_log(actionsLog(), "Picker: focusing %{public}@", runningApp(target.pid).localizedName);
        bringToFront(target);
        if (!waitUntilOnTop(target)) {
            focusWindow(target);
            waitUntilOnTop(target);
        }
        noteFocusedWindow(target);
    }
}

Window recentWindow(int number) {
    Window current = frontmostWindow();
    int n = 0;
    for (const Window& w : windowsFrontToBack(kMaxRecentWindows)) {
        if (current && w == current) continue;
        if (++n == number) return w;
    }
    return Window();
}
