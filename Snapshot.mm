// Snapshot.mm - see Snapshot.h. Main thread only.
#import <Cocoa/Cocoa.h>
#include "Snapshot.h"
#include <map>
#include <set>

static const size_t kMaxSnapshotWindows = 20;
static const size_t kMaxOnScreenWindows = 100;  // looked at, including covered ones
static const CGFloat kMinVisible = 4;  // a strip thinner than this (borders, rounding) doesn't count as visible

static NSString *nsString(const std::string& s) {
    return [NSString stringWithUTF8String:s.c_str()] ?: @"";
}

static NSDictionary *rectJSON(CGRect r) {
    return @{@"x": @(r.origin.x), @"y": @(r.origin.y), @"width": @(r.size.width), @"height": @(r.size.height)};
}

static bool parseRect(id json, CGRect& out) {
    if (![json isKindOfClass:[NSDictionary class]]) return false;
    for (NSString *key in @[@"x", @"y", @"width", @"height"]) {
        if (![json[key] isKindOfClass:[NSNumber class]]) return false;
    }
    out = CGRectMake([json[@"x"] doubleValue], [json[@"y"] doubleValue], [json[@"width"] doubleValue], [json[@"height"] doubleValue]);
    return true;
}

// ===============================
// Capture
// ===============================
// The parts of `pieces` that `cover` doesn't overlap (each piece split into up
// to four rectangles around it).
static std::vector<CGRect> subtract(const std::vector<CGRect>& pieces, CGRect cover) {
    std::vector<CGRect> result;
    for (CGRect r : pieces) {
        CGRect hit = CGRectIntersection(r, cover);
        if (CGRectIsNull(hit) || hit.size.width <= 0 || hit.size.height <= 0) {
            result.push_back(r);
            continue;
        }
        CGRect parts[4] = {
            CGRectMake(r.origin.x, r.origin.y, r.size.width, CGRectGetMinY(hit) - r.origin.y),          // above
            CGRectMake(r.origin.x, CGRectGetMaxY(hit), r.size.width, CGRectGetMaxY(r) - CGRectGetMaxY(hit)),  // below
            CGRectMake(r.origin.x, hit.origin.y, CGRectGetMinX(hit) - r.origin.x, hit.size.height),     // left
            CGRectMake(CGRectGetMaxX(hit), hit.origin.y, CGRectGetMaxX(r) - CGRectGetMaxX(hit), hit.size.height),  // right
        };
        for (CGRect p : parts) {
            if (p.size.width >= kMinVisible && p.size.height >= kMinVisible) result.push_back(p);
        }
    }
    return result;
}

// True if no part of the window can be seen: it's off the displays' visible
// areas or behind the windows in front of it.
static bool fullyCovered(CGRect frame, const std::vector<CGRect>& inFront, const std::vector<DisplayInfo>& screens) {
    std::vector<CGRect> visible;
    for (const auto& d : screens) {
        CGRect part = CGRectIntersection(frame, d.visibleFrame);
        if (!CGRectIsNull(part) && part.size.width >= kMinVisible && part.size.height >= kMinVisible) visible.push_back(part);
    }
    for (CGRect cover : inFront) {
        if (visible.empty()) break;
        visible = subtract(visible, cover);
    }
    return visible.empty();
}

NSString *captureSnapshotJSON() {
    NSMutableArray *windows = [NSMutableArray array];
    std::vector<DisplayInfo> screens = displays();
    std::vector<CGRect> inFront;  // frames of every window looked at so far
    for (const Window& w : onScreenWindowsFrontToBack(kMaxOnScreenWindows)) {
        if (windows.count >= kMaxSnapshotWindows) break;
        NSRunningApplication *app = runningApp(w.pid);
        WindowInfo info;
        if (!getWindowInfo(w, info)) continue;
        bool covered = fullyCovered(info.frame, inFront, screens);
        inFront.push_back(info.frame);
        if (!app.bundleIdentifier || covered) continue;
        DisplayInfo display = displayForWindowFrame(info.frame);
        [windows addObject:@{
            @"app": app.bundleIdentifier,
            @"appName": app.localizedName ?: app.bundleIdentifier,
            @"title": nsString(info.title),
            @"frame": rectJSON(info.frame),
            @"display": nsString(display.uuid),
            @"displayFrame": rectJSON(display.visibleFrame),
        }];
    }
    if (windows.count == 0) return nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:windows options:0 error:nil];
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
}

Snapshot parseSnapshot(id windows) {
    Snapshot result;
    if (![windows isKindOfClass:[NSArray class]]) return result;
    for (NSDictionary *json in windows) {
        if (![json isKindOfClass:[NSDictionary class]]) continue;
        SnapshotWindow s;
        auto string = [&](NSString *key) -> std::string { id v = json[key]; return [v isKindOfClass:[NSString class]] ? [v UTF8String] : ""; };
        s.bundleID = string(@"app"), s.title = string(@"title"), s.display = string(@"display");
        if (s.bundleID.empty() || !parseRect(json[@"frame"], s.frame)) continue;
        if (!parseRect(json[@"displayFrame"], s.displayFrame)) s.displayFrame = CGRectNull;
        result.push_back(s);
    }
    return result;
}

// ===============================
// Restore
// ===============================
// Same place relative to the display's visible area, scaled to its size now.
static CGRect mapRect(CGRect r, CGRect from, CGRect to) {
    if (CGRectIsNull(from) || from.size.width <= 0 || from.size.height <= 0) return r;
    CGFloat sx = to.size.width / from.size.width, sy = to.size.height / from.size.height;
    return CGRectMake(to.origin.x + (r.origin.x - from.origin.x) * sx, to.origin.y + (r.origin.y - from.origin.y) * sy,
                      r.size.width * sx, r.size.height * sy);
}

// The saved frame if its display is still there as it was. If that display
// moved or changed size, the same place on it; if it's gone, the same place on
// the main display.
static CGRect targetFrame(const SnapshotWindow& s, const std::vector<DisplayInfo>& now) {
    if (now.empty()) return s.frame;
    for (const auto& d : now) {
        if (d.uuid != s.display) continue;
        return CGRectEqualToRect(d.visibleFrame, s.displayFrame) ? s.frame : mapRect(s.frame, s.displayFrame, d.visibleFrame);
    }
    return mapRect(s.frame, s.displayFrame, now[0].visibleFrame);
}

static std::set<std::string> titleWords(const std::string& title) {
    std::set<std::string> words;
    NSCharacterSet *separators = [NSCharacterSet alphanumericCharacterSet].invertedSet;
    for (NSString *word in [nsString(title).lowercaseString componentsSeparatedByCharactersInSet:separators]) {
        if (word.length) words.insert(word.UTF8String);
    }
    return words;
}

// Share of words the titles have in common, 0-1. Titles drift (a browser shows
// the current tab, a terminal the current folder) but often keep some words.
static double titleSimilarity(const std::string& a, const std::string& b) {
    std::set<std::string> wa = titleWords(a), wb = titleWords(b);
    if (wa.empty() || wb.empty()) return 0;
    size_t common = 0;
    for (const auto& w : wa) common += wb.count(w);
    return (double)common / (double)(wa.size() + wb.size() - common);
}

std::vector<WindowState> snapshotTargets(const Snapshot& snapshot) {
    struct Candidate {
        Window window;
        std::string title;
        bool used = false;
    };
    std::set<std::string> apps;
    for (const auto& s : snapshot) apps.insert(s.bundleID);

    // The windows of the snapshot's apps that are running, front to back, with
    // their titles. Only those apps are asked, each on its own thread, so the
    // slowest of them sets the time and other apps don't matter.
    std::vector<std::pair<std::string, pid_t>> running;
    for (NSRunningApplication *app in [NSWorkspace sharedWorkspace].runningApplications) {
        if (app.bundleIdentifier && apps.count(app.bundleIdentifier.UTF8String)) {
            running.push_back({app.bundleIdentifier.UTF8String, app.processIdentifier});
        }
    }
    std::vector<std::vector<Candidate>> found(running.size());
    inParallel(running.size(), [&](size_t i) {
        WindowInfo info;
        for (const Window& w : windowsOfApp(running[i].second)) found[i].push_back({w, getWindowInfo(w, info) ? info.title : ""});
    });
    std::map<std::string, std::vector<Candidate>> byApp;
    for (size_t i = 0; i < running.size(); i++) {
        for (auto& c : found[i]) byApp[running[i].first].push_back(std::move(c));
    }

    // Match each saved window to one of its app's windows, most certain first:
    // the same title, then a similar title (at least half the words in common),
    // then the next one in stacking order. Ties go to the front-most.
    std::vector<Window> match(snapshot.size());
    const double minimum[3] = {1, 0.5, 0};
    for (int pass = 0; pass < 3; pass++) {
        for (size_t i = 0; i < snapshot.size(); i++) {
            Candidate *best = nullptr;
            double bestScore = 0;
            for (auto& c : byApp[snapshot[i].bundleID]) {
                if (match[i] || c.used) continue;
                const std::string& title = snapshot[i].title;
                double score = pass == 0 ? (!title.empty() && c.title == title) : pass == 1 ? titleSimilarity(c.title, title) : 1;
                if (score >= minimum[pass] && (!best || score > bestScore)) best = &c, bestScore = score;
            }
            if (best) match[i] = best->window, best->used = true;
        }
    }

    std::vector<DisplayInfo> now = displays();
    std::vector<WindowState> targets;
    for (size_t i = 0; i < snapshot.size(); i++) {
        if (match[i]) targets.push_back({match[i], targetFrame(snapshot[i], now), false, false});
    }
    return targets;
}
