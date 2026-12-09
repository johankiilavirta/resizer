#import <Cocoa/Cocoa.h>
#include <algorithm>
#include <cmath>
#include <map>
#include <set>
#include <unistd.h>
#include <os/log.h>
#include "WindowResizer.h"

static constexpr CGFloat kFrameMatchTolerancePx = 1.0;
static constexpr CGFloat kPlacementOverlapRatio = 0.75;
static constexpr CGFloat kPlacementEdgeSlackPx = 24.0;
static constexpr CGFloat kFullscreenRatio = 0.95;
static constexpr int kWaitPollIterations = 50;
static constexpr useconds_t kWaitPollIntervalUs = 5000;

static os_log_t libLog() {
    static os_log_t log = os_log_create("com.windowresizer.app", "windows");
    return log;
}

static bool copyBool(AXUIElementRef el, CFStringRef attr) {
    CFTypeRef value = nullptr;
    if (AXUIElementCopyAttributeValue(el, attr, &value) != kAXErrorSuccess || !value) return false;
    bool result = CFEqual(value, kCFBooleanTrue);
    CFRelease(value);
    return result;
}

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

// Accessibility uses top-left origin on the primary display; Cocoa uses bottom-left.
CGRect flipY(CGRect r, CGFloat primaryScreenHeight) {
    return CGRectMake(r.origin.x, primaryScreenHeight - r.origin.y - r.size.height, r.size.width, r.size.height);
}

static CGRect flipY(CGRect r) {
    return flipY(r, [NSScreen screens].firstObject.frame.size.height);
}

CGRect placementFrame(CGRect visible, Placement p) {
    CGFloat leftWidth = std::floor(visible.size.width / 2.0);
    CGFloat topHeight = std::floor(visible.size.height / 2.0);
    CGRect target = visible;
    switch (p) {
        case Placement::Left:
            target.size.width = leftWidth;
            break;
        case Placement::Right:
            target.origin.x += leftWidth;
            target.size.width -= leftWidth;
            break;
        case Placement::Top:
            target.size.height = topHeight;
            break;
        case Placement::Bottom:
            target.origin.y += topHeight;
            target.size.height -= topHeight;
            break;
        case Placement::Full:
            break;
    }
    return target;
}

bool isFramePlaced(CGRect frame, CGRect visible, Placement p) {
    if (visible.size.width <= 0 || visible.size.height <= 0) return false;
    CGRect target = placementFrame(visible, p);

    // Only check screen-border edges so windows with a minimum width/height still match.
    CGRect shown = CGRectIntersection(frame, visible);
    if (CGRectIsNull(shown) || shown.size.width <= 0 || shown.size.height <= 0) return false;
    CGRect inside = CGRectIntersection(shown, target);
    if (CGRectIsNull(inside) ||
        inside.size.width * inside.size.height < kPlacementOverlapRatio * shown.size.width * shown.size.height) {
        return false;
    }

    auto near = [](CGFloat a, CGFloat b) { return std::fabs(a - b) <= kPlacementEdgeSlackPx; };
    if (near(CGRectGetMinX(target), CGRectGetMinX(visible)) && !near(CGRectGetMinX(shown), CGRectGetMinX(target))) return false;
    if (near(CGRectGetMaxX(target), CGRectGetMaxX(visible)) && !near(CGRectGetMaxX(shown), CGRectGetMaxX(target))) return false;
    if (near(CGRectGetMinY(target), CGRectGetMinY(visible)) && !near(CGRectGetMinY(shown), CGRectGetMinY(target))) return false;
    if (near(CGRectGetMaxY(target), CGRectGetMaxY(visible)) && !near(CGRectGetMaxY(shown), CGRectGetMaxY(target))) return false;
    return true;
}

bool doesFrameFillScreen(CGRect frame, CGRect visible) {
    if (visible.size.width <= 0 || visible.size.height <= 0) return false;
    return frame.size.width >= visible.size.width * kFullscreenRatio &&
           frame.size.height >= visible.size.height * kFullscreenRatio;
}

// Lookup via NSWorkspace's cached list avoids a Launch Services IPC per call.
NSRunningApplication *runningApp(pid_t pid) {
    for (NSRunningApplication *app in [NSWorkspace sharedWorkspace].runningApplications) {
        if (app.processIdentifier == pid) return app;
    }
    return nil;
}

Window windowFromElement(AXUIElementRef element) {
    Window w;
    if (!element) return w;
    NSArray *values = copyAttributes(element, @[(__bridge NSString *)kAXRoleAttribute, (__bridge NSString *)kAXSubroleAttribute]);
    if (![axString(values[0]) isEqualToString:(__bridge NSString *)kAXWindowRole]) return w;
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
    CFTypeRef role = nullptr;
    if (AXUIElementCopyAttributeValue(w.element.get(), kAXRoleAttribute, &role) != kAXErrorSuccess || !role) return false;
    CFRelease(role);
    return true;
}

static NSScreen *screenForWindowFrame(CGRect axFrame) {
    NSRect frame = flipY(axFrame);
    NSPoint center = NSMakePoint(NSMidX(frame), NSMidY(frame));
    NSScreen *best = nil;
    CGFloat bestArea = 0;
    for (NSScreen *screen in [NSScreen screens]) {
        if (NSPointInRect(center, screen.frame)) return screen;
        NSRect overlap = NSIntersectionRect(frame, screen.frame);
        CGFloat area = overlap.size.width * overlap.size.height;
        if (area > bestArea) {
            bestArea = area;
            best = screen;
        }
    }
    return best ?: [NSScreen mainScreen];
}

static std::string displayUUID(NSScreen *screen) {
    NSNumber *number = screen.deviceDescription[@"NSScreenNumber"];
    if (!number) return "";
    CFUUIDRef uuid = CGDisplayCreateUUIDFromDisplayID(number.unsignedIntValue);
    if (!uuid) return "";
    CFStringRef string = CFUUIDCreateString(kCFAllocatorDefault, uuid);
    CFRelease(uuid);
    if (!string) return "";
    std::string result = ((__bridge NSString *)string).UTF8String ?: "";
    CFRelease(string);
    return result;
}

static DisplayInfo displayInfo(NSScreen *screen) {
    if (!screen) return {"", CGRectZero};
    return {displayUUID(screen), flipY(screen.visibleFrame)};
}

std::vector<DisplayInfo> displays() {
    std::vector<DisplayInfo> result;
    for (NSScreen *screen in [NSScreen screens]) {
        result.push_back(displayInfo(screen));
    }
    return result;
}

DisplayInfo displayForWindowFrame(CGRect axFrame) {
    return displayInfo(screenForWindowFrame(axFrame));
}

bool getWindowInfo(const Window& w, WindowInfo& out) {
    if (!w) return false;
    NSArray *values = copyAttributes(w.element.get(), @[
        (__bridge NSString *)kAXPositionAttribute,
        (__bridge NSString *)kAXSizeAttribute,
        (__bridge NSString *)kAXMinimizedAttribute,
        (__bridge NSString *)kAXTitleAttribute,
    ]);
    CGPoint pos;
    CGSize size;
    if (!axValue(values[0], (AXValueType)kAXValueCGPointType, &pos) ||
        !axValue(values[1], (AXValueType)kAXValueCGSizeType, &size)) {
        return false;
    }
    out.frame = CGRectMake(pos.x, pos.y, size.width, size.height);
    out.minimized = [values[2] isEqual:@YES];
    out.title = axString(values[3]).UTF8String ?: "";
    return true;
}

bool getWindowFrame(const Window& w, CGRect& out) {
    if (!w) return false;
    NSArray *values = copyAttributes(w.element.get(), @[
        (__bridge NSString *)kAXPositionAttribute,
        (__bridge NSString *)kAXSizeAttribute,
    ]);
    CGPoint pos;
    CGSize size;
    if (!axValue(values[0], (AXValueType)kAXValueCGPointType, &pos) ||
        !axValue(values[1], (AXValueType)kAXValueCGSizeType, &size)) {
        return false;
    }
    out = CGRectMake(pos.x, pos.y, size.width, size.height);
    return true;
}

static bool framesMatch(CGRect a, CGRect b) {
    return std::fabs(a.origin.x - b.origin.x) < kFrameMatchTolerancePx &&
           std::fabs(a.origin.y - b.origin.y) < kFrameMatchTolerancePx &&
           std::fabs(a.size.width - b.size.width) < kFrameMatchTolerancePx &&
           std::fabs(a.size.height - b.size.height) < kFrameMatchTolerancePx;
}

bool isWindowMinimized(const Window& w) {
    return w && copyBool(w.element.get(), kAXMinimizedAttribute);
}

bool minimizeWindow(const Window& w) {
    if (!w) return false;
    return isWindowMinimized(w) ||
           AXUIElementSetAttributeValue(w.element.get(), kAXMinimizedAttribute, kCFBooleanTrue) == kAXErrorSuccess;
}

static void unminimize(const Window& w) {
    if (isWindowMinimized(w)) {
        AXUIElementSetAttributeValue(w.element.get(), kAXMinimizedAttribute, kCFBooleanFalse);
    }
}

bool setWindowFrame(const Window& w, CGRect frame) {
    if (!w) return false;
    AXUIElementRef win = w.element.get();

    unminimize(w);

    // Chrome/Electron animate or ignore frame updates while AXEnhancedUserInterface is enabled.
    AXUIElementRef app = AXUIElementCreateApplication(w.pid);
    CFStringRef enhancedAttr = CFSTR("AXEnhancedUserInterface");
    bool hadEnhanced = app && copyBool(app, enhancedAttr);
    if (hadEnhanced) AXUIElementSetAttributeValue(app, enhancedAttr, kCFBooleanFalse);

    // macOS clamps moves that only fit at the new size (e.g. moving to a smaller display),
    // so retry once after the resize has been applied.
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
        os_log(libLog(), "Failed to set frame for pid %d (pos: %d, size: %d)", w.pid, posOK, sizeOK);
    }
    return posOK && sizeOK;
}

void raiseWindow(const Window& w) {
    if (w) AXUIElementPerformAction(w.element.get(), kAXRaiseAction);
}

void focusWindow(const Window& w) {
    if (!w) return;
    if (AXUIElementRef app = AXUIElementCreateApplication(w.pid)) {
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute, kCFBooleanTrue);
        CFRelease(app);
    }
    AXUIElementSetAttributeValue(w.element.get(), kAXMainAttribute, kCFBooleanTrue);
    AXUIElementPerformAction(w.element.get(), kAXRaiseAction);
}

bool placeWindow(const Window& w, Placement p) {
    CGRect current;
    if (!getWindowFrame(w, current)) return false;
    NSScreen *screen = screenForWindowFrame(current);
    if (!screen) return false;

    bool ok = setWindowFrame(w, placementFrame(flipY(screen.visibleFrame), p));
    raiseWindow(w);
    return ok;
}

bool windowIsPlaced(const Window& w, Placement p) {
    CGRect frame;
    if (!getWindowFrame(w, frame)) return false;
    NSScreen *screen = screenForWindowFrame(frame);
    if (!screen) return false;
    return isFramePlaced(frame, flipY(screen.visibleFrame), p);
}

bool windowFillsScreen(const Window& w) {
    CGRect frame;
    if (!getWindowFrame(w, frame)) return false;
    NSScreen *screen = screenForWindowFrame(frame);
    if (!screen) return false;
    return doesFrameFillScreen(frame, flipY(screen.visibleFrame));
}

bool isAppHidden(pid_t pid) {
    NSRunningApplication *app = runningApp(pid);
    return app && app.isHidden;
}

// Fallback for apps (e.g. Ghostty) that ignore NSRunningApplication -hide/-unhide.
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
    if (!getWindowInfo(w, info)) return false;
    out = {w, info.frame, isAppHidden(w.pid), info.minimized};
    return true;
}

static bool restoreWindowPlacement(const WindowState& s) {
    if (s.minimized) return minimizeWindow(s.window);

    CGRect now;
    if (!isWindowMinimized(s.window) && getWindowFrame(s.window, now) && framesMatch(now, s.frame)) return true;
    return setWindowFrame(s.window, s.frame);
}

size_t restoreWindowStates(const std::vector<WindowState>& states) {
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

    std::vector<std::vector<const WindowState *>> apps;
    for (auto& entry : byApp) {
        apps.push_back(std::move(entry.second));
    }
    std::vector<size_t> placed(apps.size(), 0);
    inParallel(apps.size(), [&](size_t i) {
        for (const WindowState *s : apps[i]) {
            placed[i] += restoreWindowPlacement(*s) ? 1 : 0;
        }
    });
    for (size_t n : placed) restored += n;
    return restored;
}

// Private HIServices SPI.
extern "C" AXError _AXUIElementGetWindow(AXUIElementRef element, CGWindowID *identifier);

Window frontmostWindow() {
    NSRunningApplication *front = [[NSWorkspace sharedWorkspace] frontmostApplication];
    if (!front || front.processIdentifier == getpid()) return Window();
    return focusedWindowOfApp(front.processIdentifier);
}

CGWindowID windowNumber(const Window& w) {
    if (w.number) return w.number;
    CGWindowID id = 0;
    if (!w || _AXUIElementGetWindow(w.element.get(), &id) != kAXErrorSuccess) return 0;
    return id;
}

template <class F> static bool waitFor(F done) {
    for (int i = 0; i < kWaitPollIterations; i++) {
        if (done()) return true;
        usleep(kWaitPollIntervalUs);
    }
    return done();
}

bool waitUntilOnTop(const Window& w) {
    CGWindowID id = windowNumber(w);
    return id && waitFor([&] {
        std::vector<CGWindowID> ids = onScreenWindowIDs();
        return !ids.empty() && ids[0] == id;
    });
}

bool bringToFront(const Window& w) {
    if (!isWindowAlive(w)) return false;
    if (isAppHidden(w.pid)) {
        // Wait for unhidden windows to re-enter the window server before raising,
        // otherwise they reappear at their previous z-order underneath other windows.
        unhideApp(w.pid);
        CGWindowID id = windowNumber(w);
        if (id && !isWindowMinimized(w)) {
            waitFor([&] {
                std::vector<CGWindowID> ids = onScreenWindowIDs();
                return std::find(ids.begin(), ids.end(), id) != ids.end();
            });
        }
    }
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

static std::vector<pid_t> regularApps() {
    std::vector<pid_t> pids;
    for (NSRunningApplication *app in [NSWorkspace sharedWorkspace].runningApplications) {
        if (app.activationPolicy == NSApplicationActivationPolicyRegular && app.processIdentifier != getpid()) {
            pids.push_back(app.processIdentifier);
        }
    }
    return pids;
}

using AppWindows = std::vector<Window>;
static std::map<pid_t, AppWindows> fetchWindows(const std::vector<pid_t>& pids) {
    std::vector<AppWindows> fetched(pids.size());
    inParallel(pids.size(), [&](size_t i) {
        fetched[i] = windowsOfApp(pids[i]);
        for (Window& w : fetched[i]) w.number = windowNumber(w);
    });
    std::map<pid_t, AppWindows> byApp;
    for (size_t i = 0; i < pids.size(); i++) {
        byApp.emplace(pids[i], std::move(fetched[i]));
    }
    return byApp;
}

using WindowList = std::vector<std::pair<pid_t, CGWindowID>>;
static WindowList onScreenWindowList() {
    WindowList result;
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
    for (const auto& entry : onScreenWindowList()) {
        ids.push_back(entry.second);
    }
    return ids;
}

static std::vector<Window> onScreenWindows(const WindowList& list, size_t limit, const std::map<pid_t, AppWindows>& byApp) {
    std::vector<Window> result;
    for (const auto& [pid, windowID] : list) {
        if (result.size() >= limit) break;
        auto it = byApp.find(pid);
        if (it == byApp.end()) continue;
        for (const Window& w : it->second) {
            if (w.number == windowID) {
                result.push_back(w);
                break;
            }
        }
    }
    return result;
}

std::vector<Window> onScreenWindowsFrontToBack(size_t limit) {
    WindowList list = onScreenWindowList();
    std::vector<pid_t> regular = regularApps();
    std::set<pid_t> regularSet(regular.begin(), regular.end());
    std::set<pid_t> seen;
    std::vector<pid_t> onScreen;
    for (const auto& entry : list) {
        if (regularSet.count(entry.first) && seen.insert(entry.first).second) {
            onScreen.push_back(entry.first);
        }
    }
    return onScreenWindows(list, limit, fetchWindows(onScreen));
}

std::vector<Window> windowsFrontToBack(size_t limit) {
    std::map<pid_t, AppWindows> byApp = fetchWindows(regularApps());
    std::vector<Window> result = onScreenWindows(onScreenWindowList(), limit, byApp);
    for (const auto& entry : byApp) {
        for (const Window& w : entry.second) {
            if (result.size() >= limit) return result;
            if (std::find(result.begin(), result.end(), w) == result.end()) {
                result.push_back(w);
            }
        }
    }
    return result;
}
