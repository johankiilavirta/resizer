// WindowResizer.mm - window geometry and app hide/unhide via the Accessibility API.
// Main thread only (NSScreen / NSRunningApplication), except where noted.
#import <Cocoa/Cocoa.h>
#include <algorithm>
#include <cmath>
#include <map>
#include <unistd.h>
#include <os/log.h>
#include "WindowResizer.h"

static os_log_t libLog() {
    static os_log_t log = os_log_create("com.windowresizer.app", "windows");
    return log;
}

// ===============================
// Small AX helpers
// ===============================
static bool copyString(AXUIElementRef el, CFStringRef attr, NSString **out) {
    CFTypeRef value = nullptr;
    if (AXUIElementCopyAttributeValue(el, attr, &value) != kAXErrorSuccess || !value) return false;
    if (CFGetTypeID(value) != CFStringGetTypeID()) { CFRelease(value); return false; }
    *out = (__bridge_transfer NSString *)value;
    return true;
}

static bool copyBool(AXUIElementRef el, CFStringRef attr) {
    CFTypeRef value = nullptr;
    if (AXUIElementCopyAttributeValue(el, attr, &value) != kAXErrorSuccess || !value) return false;
    bool result = CFEqual(value, kCFBooleanTrue);
    CFRelease(value);
    return result;
}

// Several attributes in one round trip to the app (each call is one, ~60 µs).
// A value the app doesn't have comes back as an error value, not a string or
// number, so callers check types.
static NSArray *copyAttributes(AXUIElementRef el, NSArray<NSString *> *names) {
    CFArrayRef values = nullptr;
    if (AXUIElementCopyMultipleAttributeValues(el, (__bridge CFArrayRef)names, 0, &values) != kAXErrorSuccess) return nil;
    NSArray *result = (__bridge_transfer NSArray *)values;
    return result.count == names.count ? result : nil;
}

static bool axValue(id value, AXValueType type, void *out) {
    return value && CFGetTypeID((__bridge CFTypeRef)value) == AXValueGetTypeID() &&
           AXValueGetValue((__bridge AXValueRef)value, type, out);
}

static NSString *axString(id value) {
    return [value isKindOfClass:[NSString class]] ? value : nil;
}

static bool setAXValue(AXUIElementRef el, CFStringRef attr, AXValueType type, const void *in) {
    AXValueRef value = AXValueCreate(type, in);
    if (!value) return false;
    AXError err = AXUIElementSetAttributeValue(el, attr, value);
    CFRelease(value);
    return err == kAXErrorSuccess;
}

void setAccessibilityTimeout(float seconds) {
    AXUIElementRef systemWide = AXUIElementCreateSystemWide();
    AXUIElementSetMessagingTimeout(systemWide, seconds);  // applies to all elements
    CFRelease(systemWide);
}

NSRunningApplication *runningApp(pid_t pid) {
    for (NSRunningApplication *app in [NSWorkspace sharedWorkspace].runningApplications) {
        if (app.processIdentifier == pid) return app;
    }
    return nil;
}

// ===============================
// Window lookup
// ===============================
Window windowFromElement(AXUIElementRef element) {
    Window w;
    if (!element) return w;

    NSArray *values = copyAttributes(element, @[(__bridge NSString *)kAXRoleAttribute, (__bridge NSString *)kAXSubroleAttribute]);
    if (![axString(values[0]) isEqualToString:(__bridge NSString *)kAXWindowRole]) return w;
    // Skip popovers, palettes, sheets, menu bar panels etc.
    NSString *subrole = axString(values[1]);
    if (subrole && ![subrole isEqualToString:(__bridge NSString *)kAXStandardWindowSubrole] &&
        ![subrole isEqualToString:(__bridge NSString *)kAXDialogSubrole]) {
        return w;
    }

    pid_t pid = 0;
    if (AXUIElementGetPid(element, &pid) != kAXErrorSuccess || pid <= 0) return w;

    w.element = AXRef::retain(element);
    w.pid = pid;
    return w;
}

Window focusedWindowOfApp(pid_t pid) {
    if (pid <= 0) return Window();
    AXUIElementRef app = AXUIElementCreateApplication(pid);
    if (!app) return Window();

    CFTypeRef focused = nullptr;
    AXError err = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute, &focused);
    CFRelease(app);
    if (err != kAXErrorSuccess || !focused) return Window();

    Window w = windowFromElement((AXUIElementRef)focused);
    CFRelease(focused);
    return w;
}

bool isWindowAlive(const Window& w) {
    if (!w) return false;
    // Any attribute read fails with kAXErrorInvalidUIElement once the window is gone.
    NSString *role = nil;
    return copyString(w.element.get(), kAXRoleAttribute, &role);
}

// ===============================
// Coordinates
// ===============================
// Accessibility uses a top-left origin anchored at the PRIMARY display (screens[0]),
// Cocoa uses a bottom-left origin anchored at the same display.
static CGFloat primaryScreenHeight() {
    NSArray<NSScreen *> *screens = [NSScreen screens];
    return screens.count ? screens[0].frame.size.height : 0;
}

static NSRect axToCocoa(CGRect r) {
    return NSMakeRect(r.origin.x, primaryScreenHeight() - r.origin.y - r.size.height, r.size.width, r.size.height);
}

static CGRect cocoaToAx(NSRect r) {
    return CGRectMake(r.origin.x, primaryScreenHeight() - r.origin.y - r.size.height, r.size.width, r.size.height);
}

// The screen holding the window's center, else the one it overlaps most.
static NSScreen *screenForWindowFrame(CGRect axFrame) {
    NSRect frame = axToCocoa(axFrame);
    NSPoint center = NSMakePoint(NSMidX(frame), NSMidY(frame));
    NSScreen *best = nil;
    CGFloat bestArea = 0;
    for (NSScreen *screen in [NSScreen screens]) {
        if (NSPointInRect(center, screen.frame)) return screen;
        NSRect overlap = NSIntersectionRect(frame, screen.frame);
        CGFloat area = overlap.size.width * overlap.size.height;
        if (area > bestArea) { bestArea = area; best = screen; }
    }
    return best ?: [NSScreen mainScreen];
}

// Stable across restarts and reconnects, unlike the display number.
static std::string displayUUID(NSScreen *screen) {
    NSNumber *number = screen.deviceDescription[@"NSScreenNumber"];
    if (!number) return "";
    CFUUIDRef uuid = CGDisplayCreateUUIDFromDisplayID(number.unsignedIntValue);
    if (!uuid) return "";
    CFStringRef string = CFUUIDCreateString(kCFAllocatorDefault, uuid);
    CFRelease(uuid);
    std::string result = ((__bridge NSString *)string).UTF8String ?: "";
    CFRelease(string);
    return result;
}

static DisplayInfo displayInfo(NSScreen *screen) {
    return {displayUUID(screen), cocoaToAx(screen.visibleFrame)};
}

std::vector<DisplayInfo> displays() {
    std::vector<DisplayInfo> result;
    for (NSScreen *screen in [NSScreen screens]) result.push_back(displayInfo(screen));
    return result;
}

DisplayInfo displayForWindowFrame(CGRect axFrame) {
    return displayInfo(screenForWindowFrame(axFrame));
}

// ===============================
// Geometry
// ===============================
bool getWindowInfo(const Window& w, WindowInfo& out) {
    if (!w) return false;
    NSArray *values = copyAttributes(w.element.get(), @[(__bridge NSString *)kAXPositionAttribute,
        (__bridge NSString *)kAXSizeAttribute, (__bridge NSString *)kAXMinimizedAttribute, (__bridge NSString *)kAXTitleAttribute]);
    CGPoint pos;
    CGSize size;
    if (!axValue(values[0], (AXValueType)kAXValueCGPointType, &pos) || !axValue(values[1], (AXValueType)kAXValueCGSizeType, &size)) {
        return false;
    }
    out.frame = CGRectMake(pos.x, pos.y, size.width, size.height);
    out.minimized = [values[2] isEqual:@YES];
    out.title = axString(values[3]).UTF8String ?: "";
    return true;
}

bool getWindowFrame(const Window& w, CGRect& out) {
    WindowInfo info;
    if (!getWindowInfo(w, info)) return false;
    out = info.frame;
    return true;
}

static bool framesMatch(CGRect a, CGRect b) {
    return std::fabs(a.origin.x - b.origin.x) < 1 && std::fabs(a.origin.y - b.origin.y) < 1 &&
           std::fabs(a.size.width - b.size.width) < 1 && std::fabs(a.size.height - b.size.height) < 1;
}

bool isWindowMinimized(const Window& w) {
    return w && copyBool(w.element.get(), kAXMinimizedAttribute);
}

static void unminimize(const Window& w) {
    if (isWindowMinimized(w)) AXUIElementSetAttributeValue(w.element.get(), kAXMinimizedAttribute, kCFBooleanFalse);
}

bool setWindowFrame(const Window& w, CGRect frame) {
    if (!w) return false;
    AXUIElementRef win = w.element.get();

    unminimize(w);

    // Chrome/Electron/etc. animate and ignore frame changes while
    // AXEnhancedUserInterface is on; switch it off for the duration.
    AXUIElementRef app = AXUIElementCreateApplication(w.pid);
    CFStringRef enhancedAttr = CFSTR("AXEnhancedUserInterface");
    bool hadEnhanced = app && copyBool(app, enhancedAttr);
    if (hadEnhanced) AXUIElementSetAttributeValue(app, enhancedAttr, kCFBooleanFalse);

    // Position, then size: the window moves, then takes its new size, with no
    // visible resize in place first. macOS keeps windows on screen, so it can
    // push a position that only fits at the new size (e.g. a big window moving
    // to a smaller display); if the result is off, set both again, now that
    // the size fits.
    CGSize size = frame.size;
    CGPoint pos = frame.origin;
    bool posOK = setAXValue(win, kAXPositionAttribute, (AXValueType)kAXValueCGPointType, &pos);
    bool sizeOK = setAXValue(win, kAXSizeAttribute, (AXValueType)kAXValueCGSizeType, &size);
    CGRect now;
    if (posOK && sizeOK && getWindowFrame(w, now) && !framesMatch(now, frame)) {
        posOK = setAXValue(win, kAXPositionAttribute, (AXValueType)kAXValueCGPointType, &pos);
        sizeOK = setAXValue(win, kAXSizeAttribute, (AXValueType)kAXValueCGSizeType, &size);
    }

    if (hadEnhanced) AXUIElementSetAttributeValue(app, enhancedAttr, kCFBooleanTrue);
    if (app) CFRelease(app);

    if (!posOK || !sizeOK) {
        NSRunningApplication *a = [NSRunningApplication runningApplicationWithProcessIdentifier:w.pid];
        os_log(libLog(), "Failed to set frame for a %{public}@ window (position ok: %d, size ok: %d)",
               a.localizedName, posOK, sizeOK);
    }
    return posOK && sizeOK;
}

void raiseWindow(const Window& w) {
    if (w) AXUIElementPerformAction(w.element.get(), kAXRaiseAction);
}

void focusWindow(const Window& w) {
    if (!w) return;
    AXUIElementRef app = AXUIElementCreateApplication(w.pid);
    if (app) {
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute, kCFBooleanTrue);
        CFRelease(app);
    }
    AXUIElementSetAttributeValue(w.element.get(), kAXMainAttribute, kCFBooleanTrue);
    AXUIElementPerformAction(w.element.get(), kAXRaiseAction);
}

// Where a placement puts a window on a screen (Cocoa coordinates).
static NSRect placementFrame(NSRect visible, Placement p) {
    CGFloat leftWidth = std::floor(visible.size.width / 2.0);
    CGFloat topHeight = std::floor(visible.size.height / 2.0);
    NSRect target = visible;  // origin at the bottom left
    switch (p) {
        case Placement::Left:
            target.size.width = leftWidth;
            break;
        case Placement::Right:
            target.origin.x += leftWidth;
            target.size.width = visible.size.width - leftWidth;
            break;
        case Placement::Top:
            target.origin.y += visible.size.height - topHeight;
            target.size.height = topHeight;
            break;
        case Placement::Bottom:
            target.size.height = visible.size.height - topHeight;
            break;
        case Placement::Full:
            break;
    }
    return target;
}

bool placeWindow(const Window& w, Placement p) {
    CGRect current;
    if (!getWindowFrame(w, current)) return false;

    NSRect visible = screenForWindowFrame(current).visibleFrame;  // excludes menu bar and Dock
    bool ok = setWindowFrame(w, cocoaToAx(placementFrame(visible, p)));
    raiseWindow(w);
    return ok;
}

bool windowIsPlaced(const Window& w, Placement p) {
    CGRect frame;
    if (!getWindowFrame(w, frame)) return false;
    NSRect visibleCocoa = screenForWindowFrame(frame).visibleFrame;
    CGRect visible = cocoaToAx(visibleCocoa);
    CGRect target = cocoaToAx(placementFrame(visibleCocoa, p));

    // Only what's on screen counts, and only the edges on the screen's border
    // have to line up: an app that can't get smaller than half the screen (a
    // minimum size) sticks out past the middle or off the screen edge.
    CGRect shown = CGRectIntersection(frame, visible);
    if (CGRectIsNull(shown)) return false;
    CGRect inside = CGRectIntersection(shown, target);  // mostly in its half: at least 3/4
    if (CGRectIsNull(inside) || inside.size.width * inside.size.height < 0.75 * shown.size.width * shown.size.height) return false;

    const CGFloat slack = 24;  // some apps size in steps (a terminal's character grid)
    auto near = [&](CGFloat a, CGFloat b) { return std::fabs(a - b) <= slack; };
    if (near(CGRectGetMinX(target), CGRectGetMinX(visible)) && !near(CGRectGetMinX(shown), CGRectGetMinX(target))) return false;
    if (near(CGRectGetMaxX(target), CGRectGetMaxX(visible)) && !near(CGRectGetMaxX(shown), CGRectGetMaxX(target))) return false;
    if (near(CGRectGetMinY(target), CGRectGetMinY(visible)) && !near(CGRectGetMinY(shown), CGRectGetMinY(target))) return false;
    if (near(CGRectGetMaxY(target), CGRectGetMaxY(visible)) && !near(CGRectGetMaxY(shown), CGRectGetMaxY(target))) return false;
    return true;
}

bool windowFillsScreen(const Window& w) {
    CGRect frame;
    if (!getWindowFrame(w, frame)) return false;
    NSRect visible = screenForWindowFrame(frame).visibleFrame;
    return frame.size.width >= visible.size.width * 0.95 &&
           frame.size.height >= visible.size.height * 0.95;
}

// ===============================
// Hide / restore
// ===============================
bool isAppHidden(pid_t pid) {
    NSRunningApplication *app = runningApp(pid);
    return app && app.isHidden;
}

// Some apps (seen with Ghostty) refuse -hide / -unhide; ask through Accessibility instead.
static bool setHiddenAX(pid_t pid, bool hidden) {
    AXUIElementRef app = AXUIElementCreateApplication(pid);
    if (!app) return false;
    AXError err = AXUIElementSetAttributeValue(app, kAXHiddenAttribute, hidden ? kCFBooleanTrue : kCFBooleanFalse);
    CFRelease(app);
    return err == kAXErrorSuccess;
}

bool hideApp(pid_t pid) {
    NSRunningApplication *app = runningApp(pid);
    if (!app) return false;
    if ([app hide] || setHiddenAX(pid, true)) return true;
    os_log(libLog(), "Failed to hide %{public}@", app.localizedName);
    return false;
}

bool unhideApp(pid_t pid) {
    NSRunningApplication *app = runningApp(pid);
    return app && (!app.isHidden || [app unhide] || setHiddenAX(pid, false));
}

bool getWindowState(const Window& w, WindowState& out) {
    WindowInfo info;
    if (!getWindowInfo(w, info)) return false;  // never invent a frame
    out = {w, info.frame, isAppHidden(w.pid), info.minimized};
    return true;
}

// The window part of restoring: minimized or not, and the frame. Only
// Accessibility calls, so it can run off the main thread.
static bool restoreWindowPlacement(const WindowState& s) {
    if (s.minimized) {
        return isWindowMinimized(s.window) ||
               AXUIElementSetAttributeValue(s.window.element.get(), kAXMinimizedAttribute, kCFBooleanTrue) ==
                   kAXErrorSuccess;
    }

    // Leave windows that are already in place alone (e.g. undoing a window
    // switch only changes which window is in front).
    CGRect now;
    if (!isWindowMinimized(s.window) && getWindowFrame(s.window, now) && framesMatch(now, s.frame)) return true;
    return setWindowFrame(s.window, s.frame);  // also un-minimizes
}

size_t restoreWindowStates(const std::vector<WindowState>& states) {
    // Hide or show the apps here (NSRunningApplication wants the main thread).
    size_t restored = 0;
    std::map<pid_t, std::vector<const WindowState *>> byApp;
    for (const auto& s : states) {
        if (!isWindowAlive(s.window)) continue;
        if (s.appHidden) {
            restored += hideApp(s.window.pid) ? 1 : 0;
        } else {
            unhideApp(s.window.pid);
            byApp[s.window.pid].push_back(&s);
        }
    }

    // Then place the windows, one app per thread: each Accessibility call waits
    // for its app to answer, so doing the apps one after another would move the
    // windows one after another.
    std::vector<const std::vector<const WindowState *> *> apps;
    for (const auto& entry : byApp) apps.push_back(&entry.second);
    std::vector<size_t> placed(apps.size(), 0);  // per app, so no thread shares a counter
    size_t *placedPerApp = placed.data();
    const auto *const *appList = apps.data();
    dispatch_apply(apps.size(), DISPATCH_APPLY_AUTO, ^(size_t i) {
        for (const WindowState *s : *appList[i]) placedPerApp[i] += restoreWindowPlacement(*s) ? 1 : 0;
    });
    for (size_t n : placed) restored += n;
    return restored;
}

// ===============================
// Window picker support
// ===============================
// Private but long-stable HIServices call (used by Rectangle, AltTab, yabai)
// that maps an AX window to its CGWindowID, so AX windows can be put in the
// on-screen stacking order.
extern "C" AXError _AXUIElementGetWindow(AXUIElementRef element, CGWindowID *identifier);

Window frontmostWindow() {
    NSRunningApplication *front = [[NSWorkspace sharedWorkspace] frontmostApplication];
    if (!front || front.processIdentifier == getpid()) return Window();  // our settings panel
    return focusedWindowOfApp(front.processIdentifier);
}

std::string windowTitle(const Window& w) {
    NSString *title = nil;
    if (!w || !copyString(w.element.get(), kAXTitleAttribute, &title)) return "";
    return title.UTF8String ?: "";
}

CGWindowID windowNumber(const Window& w) {
    if (w.number) return w.number;
    CGWindowID id = 0;
    if (!w || _AXUIElementGetWindow(w.element.get(), &id) != kAXErrorSuccess) return 0;
    return id;
}

bool bringToFront(const Window& w) {
    if (!isWindowAlive(w)) return false;
    unhideApp(w.pid);
    unminimize(w);
    focusWindow(w);
    return true;
}

std::vector<Window> windowsOfApp(pid_t pid) {
    std::vector<Window> result;
    AXUIElementRef app = AXUIElementCreateApplication(pid);
    if (!app) return result;
    CFTypeRef windows = nullptr;
    if (AXUIElementCopyAttributeValue(app, kAXWindowsAttribute, &windows) == kAXErrorSuccess && windows) {
        if (CFGetTypeID(windows) == CFArrayGetTypeID()) {
            CFArrayRef array = (CFArrayRef)windows;
            for (CFIndex i = 0; i < CFArrayGetCount(array); i++) {
                Window w = windowFromElement((AXUIElementRef)CFArrayGetValueAtIndex(array, i));
                if (w) result.push_back(w);
            }
        }
        CFRelease(windows);
    }
    CFRelease(app);
    return result;
}

// Regular apps (the ones with windows in the Dock sense), not this one.
static std::vector<pid_t> regularApps() {
    std::vector<pid_t> pids;
    for (NSRunningApplication *app in [NSWorkspace sharedWorkspace].runningApplications) {
        if (app.activationPolicy == NSApplicationActivationPolicyRegular && app.processIdentifier != getpid()) {
            pids.push_back(app.processIdentifier);
        }
    }
    return pids;
}

// These apps' windows, with their numbers, asked one app per thread: each app
// answers at its own pace, so the slowest one sets the time instead of the sum.
using AppWindows = std::vector<Window>;
static std::map<pid_t, AppWindows> fetchWindows(const std::vector<pid_t>& pids) {
    std::vector<AppWindows> fetched(pids.size());
    AppWindows *out = fetched.data();
    const pid_t *in = pids.data();
    dispatch_apply(pids.size(), DISPATCH_APPLY_AUTO, ^(size_t i) {
        @autoreleasepool {
            out[i] = windowsOfApp(in[i]);
            for (Window& w : out[i]) w.number = windowNumber(w);
        }
    });
    std::map<pid_t, AppWindows> byApp;
    for (size_t i = 0; i < pids.size(); i++) byApp.emplace(pids[i], std::move(fetched[i]));
    return byApp;
}

// Normal (layer 0) on-screen windows, front to back, as {owner pid, CGWindowID}.
static std::vector<std::pair<pid_t, CGWindowID>> onScreenWindowList() {
    std::vector<std::pair<pid_t, CGWindowID>> result;
    CFArrayRef list = CGWindowListCopyWindowInfo(
        kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID);
    if (!list) return result;
    for (NSDictionary *info in (__bridge NSArray *)list) {
        if ([info[(id)kCGWindowLayer] intValue] != 0) continue;
        result.push_back({[info[(id)kCGWindowOwnerPID] intValue], [info[(id)kCGWindowNumber] unsignedIntValue]});
    }
    CFRelease(list);
    return result;
}

std::vector<CGWindowID> onScreenWindowIDs() {
    std::vector<CGWindowID> ids;
    for (const auto& entry : onScreenWindowList()) ids.push_back(entry.second);
    return ids;
}

// On-screen windows in stacking order (front first).
using WindowList = std::vector<std::pair<pid_t, CGWindowID>>;
static std::vector<Window> onScreenWindows(const WindowList& list, size_t limit, const std::map<pid_t, AppWindows>& byApp) {
    std::vector<Window> result;
    for (const auto& [pid, windowID] : list) {
        if (result.size() >= limit) break;
        auto it = byApp.find(pid);
        if (it == byApp.end()) continue;  // not a regular app
        for (const Window& w : it->second) {
            if (w.number == windowID) { result.push_back(w); break; }
        }
    }
    return result;
}

std::vector<Window> onScreenWindowsFrontToBack(size_t limit) {
    WindowList list = onScreenWindowList();
    std::vector<pid_t> regular = regularApps(), onScreen;
    for (const auto& entry : list) {
        if (std::find(regular.begin(), regular.end(), entry.first) != regular.end() &&
            std::find(onScreen.begin(), onScreen.end(), entry.first) == onScreen.end()) {
            onScreen.push_back(entry.first);
        }
    }
    return onScreenWindows(list, limit, fetchWindows(onScreen));
}

std::vector<Window> windowsFrontToBack(size_t limit) {
    std::map<pid_t, AppWindows> byApp = fetchWindows(regularApps());
    std::vector<Window> result = onScreenWindows(onScreenWindowList(), limit, byApp);
    // Then the ones that aren't on screen: minimized, or their app is hidden.
    for (const auto& entry : byApp) {
        for (const Window& w : entry.second) {
            if (result.size() >= limit) return result;
            if (std::find(result.begin(), result.end(), w) == result.end()) result.push_back(w);
        }
    }
    return result;
}
