#import <Foundation/Foundation.h>
#import <Carbon/Carbon.h>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include "Config.h"
#include "Snapshot.h"
#include "WindowResizer.h"

static int g_passed = 0;
static int g_failed = 0;

#define EXPECT(cond)                                                        \
    do {                                                                    \
        if (cond) {                                                         \
            g_passed++;                                                     \
        } else {                                                            \
            g_failed++;                                                     \
            fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond); \
        }                                                                   \
    } while (0)

static bool rectNear(CGRect a, CGRect b, CGFloat eps = 0.01) {
    return std::fabs(a.origin.x - b.origin.x) <= eps &&
           std::fabs(a.origin.y - b.origin.y) <= eps &&
           std::fabs(a.size.width - b.size.width) <= eps &&
           std::fabs(a.size.height - b.size.height) <= eps;
}

static void testFlipY() {
    CGRect cocoa = CGRectMake(100, 200, 600, 400);
    CGRect ax = flipY(cocoa, 1080);
    EXPECT(rectNear(ax, CGRectMake(100, 480, 600, 400)));
    EXPECT(rectNear(flipY(ax, 1080), cocoa));

    CGRect upperAX = CGRectMake(0, -900, 1440, 875);
    EXPECT(rectNear(flipY(flipY(upperAX, 1080), 1080), upperAX));
}

static void testPlacementFrames() {
    CGRect visible = CGRectMake(0, 25, 1440, 875);
    CGRect left = placementFrame(visible, Placement::Left);
    CGRect right = placementFrame(visible, Placement::Right);
    EXPECT(rectNear(left, CGRectMake(0, 25, 720, 875)));
    EXPECT(rectNear(right, CGRectMake(720, 25, 720, 875)));

    CGRect top = placementFrame(visible, Placement::Top);
    CGRect bottom = placementFrame(visible, Placement::Bottom);
    EXPECT(rectNear(top, CGRectMake(0, 25, 1440, 437)));
    EXPECT(rectNear(bottom, CGRectMake(0, 462, 1440, 438)));
    EXPECT(CGRectGetMaxY(top) == CGRectGetMinY(bottom));
    EXPECT(CGRectGetMaxY(bottom) == CGRectGetMaxY(visible));

    CGRect oddWidth = CGRectMake(10, 25, 1001, 600);
    CGRect l = placementFrame(oddWidth, Placement::Left);
    CGRect r = placementFrame(oddWidth, Placement::Right);
    EXPECT(l.size.width == 500 && r.size.width == 501);
    EXPECT(CGRectGetMaxX(l) == CGRectGetMinX(r));

    EXPECT(rectNear(placementFrame(visible, Placement::Full), visible));
}

static void testPlacementDetection() {
    CGRect visible = CGRectMake(0, 25, 1440, 875);
    EXPECT(isFramePlaced(CGRectMake(0, 25, 720, 875), visible, Placement::Left));
    EXPECT(isFramePlaced(CGRectMake(720, 25, 720, 875), visible, Placement::Right));
    EXPECT(isFramePlaced(CGRectMake(0, 25, 1440, 437), visible, Placement::Top));
    EXPECT(isFramePlaced(CGRectMake(0, 462, 1440, 438), visible, Placement::Bottom));

    EXPECT(isFramePlaced(CGRectMake(0, 25, 710, 860), visible, Placement::Left));
    EXPECT(isFramePlaced(CGRectMake(0, 25, 820, 875), visible, Placement::Left));
    EXPECT(!isFramePlaced(CGRectMake(600, 25, 840, 875), visible, Placement::Left));
    EXPECT(!isFramePlaced(CGRectMake(2000, 25, 720, 875), visible, Placement::Left));
    EXPECT(!isFramePlaced(CGRectMake(0, 25, 0, 875), visible, Placement::Left));
    EXPECT(!isFramePlaced(CGRectMake(0, 25, 720, 875), CGRectZero, Placement::Left));

    EXPECT(doesFrameFillScreen(visible, visible));
    EXPECT(doesFrameFillScreen(CGRectMake(0, 25, 1380, 840), visible));
    EXPECT(!doesFrameFillScreen(CGRectMake(0, 25, 720, 875), visible));
    EXPECT(!doesFrameFillScreen(visible, CGRectZero));
}

static void testOcclusion() {
    std::vector<DisplayInfo> screens = {{"main", CGRectMake(0, 25, 1440, 875)}};
    CGRect full = CGRectMake(0, 25, 1440, 875);
    CGRect left = CGRectMake(0, 25, 720, 875);
    CGRect right = CGRectMake(720, 25, 720, 875);

    EXPECT(!isFrameCovered(full, {}, screens));
    EXPECT(!isFrameCovered(full, {left}, screens));
    EXPECT(isFrameCovered(full, {left, right}, screens));
    EXPECT(isFrameCovered(CGRectMake(2000, 25, 500, 500), {}, screens));
    EXPECT(isFrameCovered(full, {CGRectMake(2, 25, 1438, 875)}, screens));

    auto pieces = subtractRect({CGRectMake(0, 0, 100, 100)}, CGRectMake(25, 25, 50, 50));
    EXPECT(pieces.size() == 4);
}

static void testSnapshotDisplayMapping() {
    DisplayInfo laptop{"laptop", CGRectMake(0, 25, 1440, 875)};
    DisplayInfo external{"external", CGRectMake(1440, 0, 2560, 1440)};
    SnapshotWindow s{"com.test.app", "Doc", CGRectMake(1440, 0, 1280, 1440), "external", external.visibleFrame};

    EXPECT(rectNear(snapshotTargetFrame(s, {laptop, external}), s.frame));

    DisplayInfo smallerExternal{"external", CGRectMake(1440, 0, 1920, 1080)};
    EXPECT(rectNear(snapshotTargetFrame(s, {laptop, smallerExternal}), CGRectMake(1440, 0, 960, 1080)));
    EXPECT(rectNear(snapshotTargetFrame(s, {laptop}), CGRectMake(0, 25, 720, 875)));

    SnapshotWindow noDisplayFrame = s;
    noDisplayFrame.displayFrame = CGRectNull;
    EXPECT(rectNear(snapshotTargetFrame(noDisplayFrame, {laptop}), s.frame));
}

static void testSnapshotMatching() {
    EXPECT(titleSimilarity("resizer - zsh", "resizer - zsh") == 1.0);
    EXPECT(titleSimilarity("Project: Alpha (Main)", "project alpha main") == 1.0);
    EXPECT(titleSimilarity("src/main.swift - Xcode", "src/app.swift - Xcode") >= 0.5);
    EXPECT(titleSimilarity("", "Anything") == 0.0);

    Snapshot snap = {
        {"com.term", "work — zsh", CGRectMake(0, 0, 500, 500), "main", CGRectNull},
        {"com.term", "resizer — git status", CGRectMake(500, 0, 500, 500), "main", CGRectNull},
        {"com.term", "notes", CGRectMake(0, 500, 500, 500), "main", CGRectNull},
        {"com.closed", "Missing", CGRectMake(0, 0, 400, 400), "main", CGRectNull},
    };
    std::map<std::string, std::vector<std::string>> open = {
        {"com.term", {"resizer — git diff", "scratch", "work — zsh"}},
    };

    auto matched = matchSnapshotWindows(snap, open);
    EXPECT(matched.size() == 4);
    EXPECT(matched[0] == 2);
    EXPECT(matched[1] == 0);
    EXPECT(matched[2] == 1);
    EXPECT(matched[3] == -1);

    Snapshot tieSnap = {
        {"com.term", "foo bar", CGRectZero, "", CGRectNull},
        {"com.term", "foo baz", CGRectZero, "", CGRectNull},
    };
    std::map<std::string, std::vector<std::string>> tieOpen = {
        {"com.term", {"foo alpha", "foo beta"}},
    };
    auto tieMatched = matchSnapshotWindows(tieSnap, tieOpen);
    EXPECT(tieMatched[0] == 0);
    EXPECT(tieMatched[1] == 1);
}

static void testSnapshotParsing() {
    NSArray *raw = @[
        @{
            @"app": @"com.apple.Terminal",
            @"title": @"zsh",
            @"display": @"main",
            @"frame": @{@"x": @10, @"y": @20, @"width": @800, @"height": @600},
            @"displayFrame": @{@"x": @0, @"y": @25, @"width": @1440, @"height": @875},
        },
        @{@"app": @"com.invalid.missingFrame"},
        @{@"app": @"com.apple.Safari", @"frame": @{@"x": @0, @"y": @0, @"width": @500, @"height": @500}},
    ];
    Snapshot parsed = parseSnapshot(raw);
    EXPECT(parsed.size() == 2);
    EXPECT(parsed[0].bundleID == "com.apple.Terminal");
    EXPECT(parsed[0].title == "zsh");
    EXPECT(rectNear(parsed[0].frame, CGRectMake(10, 20, 800, 600)));
    EXPECT(rectNear(parsed[0].displayFrame, CGRectMake(0, 25, 1440, 875)));
    EXPECT(parsed[1].bundleID == "com.apple.Safari");
    EXPECT(CGRectIsNull(parsed[1].displayFrame));
}

static void testConfigAndModifiers() {
    CGEventFlags ctrlOpt = kCGEventFlagMaskControl | kCGEventFlagMaskAlternate;
    EXPECT(parseModifierList(@[@"control", @"option"]) == ctrlOpt);
    EXPECT(parseModifierList(@[@"CTRL", @"Alt"]) == ctrlOpt);

    CGEventFlags leftShift = parseModifierList(@[@"control", @"leftShift"]);
    CGEventFlags rightShift = parseModifierList(@[@"control", @"rightShift"]);
    CGEventFlags eitherShift = parseModifierList(@[@"control", @"shift"]);

    EXPECT(modifiersMatch(leftShift, leftShift));
    EXPECT(!modifiersMatch(rightShift, leftShift));
    EXPECT(!modifiersMatch(eitherShift, leftShift));
    EXPECT(modifiersMatch(leftShift, eitherShift));
    EXPECT(modifiersMatch(rightShift, eitherShift));

    AppConfig defaults = parseAppConfigJSON(nil);
    EXPECT(defaults.pickerEnabled);
    EXPECT(defaults.keybindings[Action::ResizeLeft].keycode == kVK_LeftArrow);
    EXPECT(defaults.keybindings[Action::RestoreSnapshot].keycode == kModifierChordKeycode);

    AppConfig bad = parseAppConfigJSON([@"{not json" dataUsingEncoding:NSUTF8StringEncoding]);
    EXPECT(bad.keybindings[Action::HideAll].keycode == kVK_ANSI_Z);

    NSString *json = @"{"
        "\"windowPicker\": {\"enabled\": false, \"modifiers\": [\"control\", \"shift\"]},"
        "\"snapshot\": [{\"app\": \"com.apple.Terminal\", \"frame\": {\"x\": 0, \"y\": 25, \"width\": 720, \"height\": 875}}],"
        "\"keybindings\": {"
            "\"resizeLeft\": {\"keycode\": 0, \"modifiers\": [\"command\", \"option\"]},"
            "\"hide\": {\"keycode\": 125, \"modifiers\": [\"control\", \"command\"], \"enabled\": false}"
        "}"
    "}";
    AppConfig custom = parseAppConfigJSON([json dataUsingEncoding:NSUTF8StringEncoding]);
    EXPECT(!custom.pickerEnabled);
    EXPECT(custom.pickerModifiers == (kCGEventFlagMaskControl | kCGEventFlagMaskShift));
    EXPECT(custom.keybindings[Action::ResizeLeft].keycode == 0);
    EXPECT(custom.keybindings[Action::ResizeLeft].modifiers == (kCGEventFlagMaskCommand | kCGEventFlagMaskAlternate));
    EXPECT(!custom.keybindings[Action::Hide].enabled);
    EXPECT(custom.keybindings[Action::Fullscreen].enabled);
    EXPECT(custom.snapshot.size() == 1);
    EXPECT(custom.snapshot[0].bundleID == "com.apple.Terminal");
}

int main() {
    @autoreleasepool {
        testFlipY();
        testPlacementFrames();
        testPlacementDetection();
        testOcclusion();
        testSnapshotDisplayMapping();
        testSnapshotMatching();
        testSnapshotParsing();
        testConfigAndModifiers();
    }
    printf("CoreTests: %d passed, %d failed\n", g_passed, g_failed);
    return g_failed == 0 ? 0 : 1;
}
