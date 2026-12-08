#import <Cocoa/Cocoa.h>
#include "Snapshot.h"
#include <set>

static constexpr size_t kMaxSnapshotWindows = 20;
static constexpr size_t kMaxOnScreenWindows = 100;
static constexpr CGFloat kMinVisibleStripPx = 4.0;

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
    out = CGRectMake([json[@"x"] doubleValue], [json[@"y"] doubleValue],
                     [json[@"width"] doubleValue], [json[@"height"] doubleValue]);
    return true;
}

std::vector<CGRect> subtractRect(const std::vector<CGRect>& pieces, CGRect cover) {
    std::vector<CGRect> result;
    for (CGRect r : pieces) {
        CGRect hit = CGRectIntersection(r, cover);
        if (CGRectIsNull(hit) || hit.size.width <= 0 || hit.size.height <= 0) {
            result.push_back(r);
            continue;
        }
        CGRect parts[4] = {
            CGRectMake(r.origin.x, r.origin.y, r.size.width, CGRectGetMinY(hit) - r.origin.y),
            CGRectMake(r.origin.x, CGRectGetMaxY(hit), r.size.width, CGRectGetMaxY(r) - CGRectGetMaxY(hit)),
            CGRectMake(r.origin.x, hit.origin.y, CGRectGetMinX(hit) - r.origin.x, hit.size.height),
            CGRectMake(CGRectGetMaxX(hit), hit.origin.y, CGRectGetMaxX(r) - CGRectGetMaxX(hit), hit.size.height),
        };
        for (CGRect p : parts) {
            if (p.size.width >= kMinVisibleStripPx && p.size.height >= kMinVisibleStripPx) {
                result.push_back(p);
            }
        }
    }
    return result;
}

bool isFrameCovered(CGRect frame, const std::vector<CGRect>& inFront, const std::vector<DisplayInfo>& screens) {
    std::vector<CGRect> visible;
    for (const auto& d : screens) {
        CGRect part = CGRectIntersection(frame, d.visibleFrame);
        if (!CGRectIsNull(part) && part.size.width >= kMinVisibleStripPx && part.size.height >= kMinVisibleStripPx) {
            visible.push_back(part);
        }
    }
    for (CGRect cover : inFront) {
        if (visible.empty()) break;
        visible = subtractRect(visible, cover);
    }
    return visible.empty();
}

NSString *captureSnapshotJSON() {
    NSMutableArray *windows = [NSMutableArray array];
    std::vector<DisplayInfo> screens = displays();
    std::vector<CGRect> inFront;
    for (const Window& w : onScreenWindowsFrontToBack(kMaxOnScreenWindows)) {
        if (windows.count >= kMaxSnapshotWindows) break;
        NSRunningApplication *app = runningApp(w.pid);
        WindowInfo info;
        if (!getWindowInfo(w, info)) continue;
        bool covered = isFrameCovered(info.frame, inFront, screens);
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
        auto readString = [&](NSString *key) -> std::string {
            id v = json[key];
            return [v isKindOfClass:[NSString class]] ? ([v UTF8String] ?: "") : "";
        };
        SnapshotWindow s;
        s.bundleID = readString(@"app");
        s.title = readString(@"title");
        s.display = readString(@"display");
        if (s.bundleID.empty() || !parseRect(json[@"frame"], s.frame)) continue;
        if (!parseRect(json[@"displayFrame"], s.displayFrame)) s.displayFrame = CGRectNull;
        result.push_back(s);
    }
    return result;
}

static CGRect mapRect(CGRect r, CGRect from, CGRect to) {
    if (CGRectIsNull(from) || from.size.width <= 0 || from.size.height <= 0) return r;
    CGFloat sx = to.size.width / from.size.width;
    CGFloat sy = to.size.height / from.size.height;
    return CGRectMake(to.origin.x + (r.origin.x - from.origin.x) * sx,
                      to.origin.y + (r.origin.y - from.origin.y) * sy,
                      r.size.width * sx, r.size.height * sy);
}

CGRect snapshotTargetFrame(const SnapshotWindow& s, const std::vector<DisplayInfo>& now) {
    if (now.empty()) return s.frame;
    for (const auto& d : now) {
        if (d.uuid != s.display) continue;
        return CGRectEqualToRect(d.visibleFrame, s.displayFrame)
            ? s.frame
            : mapRect(s.frame, s.displayFrame, d.visibleFrame);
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

double titleSimilarity(const std::string& a, const std::string& b) {
    std::set<std::string> wa = titleWords(a);
    std::set<std::string> wb = titleWords(b);
    if (wa.empty() || wb.empty()) return 0;
    size_t common = 0;
    for (const auto& w : wa) common += wb.count(w);
    return (double)common / (double)(wa.size() + wb.size() - common);
}

std::vector<int> matchSnapshotWindows(const Snapshot& snapshot,
                                      const std::map<std::string, std::vector<std::string>>& openTitlesByApp) {
    enum MatchPass { ExactTitle, SimilarTitle, StackingOrder };
    constexpr double kMinScore[3] = {1.0, 0.5, 0.0};

    std::map<std::string, std::vector<bool>> used;
    for (const auto& [bundleID, titles] : openTitlesByApp) {
        used[bundleID] = std::vector<bool>(titles.size(), false);
    }

    std::vector<int> matched(snapshot.size(), -1);
    for (MatchPass pass : {ExactTitle, SimilarTitle, StackingOrder}) {
        for (size_t i = 0; i < snapshot.size(); i++) {
            if (matched[i] >= 0) continue;
            auto it = openTitlesByApp.find(snapshot[i].bundleID);
            if (it == openTitlesByApp.end()) continue;

            const auto& titles = it->second;
            auto& appUsed = used[snapshot[i].bundleID];
            int bestIndex = -1;
            double bestScore = 0;

            for (size_t j = 0; j < titles.size(); j++) {
                if (appUsed[j]) continue;
                const std::string& savedTitle = snapshot[i].title;
                double score = 1.0;
                if (pass == ExactTitle) {
                    score = (!savedTitle.empty() && titles[j] == savedTitle) ? 1.0 : 0.0;
                } else if (pass == SimilarTitle) {
                    score = titleSimilarity(titles[j], savedTitle);
                }
                if (score >= kMinScore[pass] && (bestIndex < 0 || score > bestScore)) {
                    bestIndex = (int)j;
                    bestScore = score;
                }
            }
            if (bestIndex >= 0) {
                matched[i] = bestIndex;
                appUsed[(size_t)bestIndex] = true;
            }
        }
    }
    return matched;
}

std::vector<WindowState> snapshotTargets(const Snapshot& snapshot) {
    std::set<std::string> apps;
    for (const auto& s : snapshot) apps.insert(s.bundleID);

    std::vector<std::pair<std::string, pid_t>> running;
    for (NSRunningApplication *app in [NSWorkspace sharedWorkspace].runningApplications) {
        if (app.bundleIdentifier && apps.count(app.bundleIdentifier.UTF8String)) {
            running.push_back({app.bundleIdentifier.UTF8String, app.processIdentifier});
        }
    }

    struct OpenWindow {
        Window window;
        std::string title;
    };
    std::vector<std::vector<OpenWindow>> found(running.size());
    inParallel(running.size(), [&](size_t i) {
        WindowInfo info;
        for (const Window& w : windowsOfApp(running[i].second)) {
            found[i].push_back({w, getWindowInfo(w, info) ? info.title : ""});
        }
    });

    std::map<std::string, std::vector<Window>> windowsByApp;
    std::map<std::string, std::vector<std::string>> titlesByApp;
    for (size_t i = 0; i < running.size(); i++) {
        for (auto& entry : found[i]) {
            windowsByApp[running[i].first].push_back(std::move(entry.window));
            titlesByApp[running[i].first].push_back(std::move(entry.title));
        }
    }

    std::vector<int> matched = matchSnapshotWindows(snapshot, titlesByApp);
    std::vector<DisplayInfo> now = displays();
    std::vector<WindowState> targets;
    for (size_t i = 0; i < snapshot.size(); i++) {
        if (matched[i] >= 0) {
            const Window& w = windowsByApp[snapshot[i].bundleID][(size_t)matched[i]];
            targets.push_back({w, snapshotTargetFrame(snapshot[i], now), false, false});
        }
    }
    return targets;
}
