#import <Cocoa/Cocoa.h>
#import <Carbon/Carbon.h>
#include <os/log.h>
#include "Config.h"

static os_log_t configLog() {
    static os_log_t log = os_log_create("com.windowresizer.app", "config");
    return log;
}

static constexpr CGEventFlags kCtrlCmd = kCGEventFlagMaskControl | kCGEventFlagMaskCommand;
static constexpr CGEventFlags kDefaultPickerModifiers =
    kCGEventFlagMaskControl | kCGEventFlagMaskAlternate | kCGEventFlagMaskCommand;

static const struct {
    const char *name;
    Action action;
    Keybinding key;
} kActions[] = {
    {"resizeLeft", Action::ResizeLeft, {kVK_LeftArrow, kCtrlCmd, true}},
    {"resizeRight", Action::ResizeRight, {kVK_RightArrow, kCtrlCmd, true}},
    {"splitSideBySide", Action::SplitSideBySide, {kVK_ANSI_Slash, kCtrlCmd, true}},
    {"splitStacked", Action::SplitStacked, {kVK_ANSI_Minus, kCtrlCmd, true}},
    {"hide", Action::Hide, {kVK_DownArrow, kCtrlCmd, true}},
    {"unhide", Action::Unhide, {kVK_UpArrow, kCtrlCmd, true}},
    {"hideAll", Action::HideAll, {kVK_ANSI_Z, kCGEventFlagMaskControl | kCGEventFlagMaskAlternate, true}},
    {"fullscreen", Action::Fullscreen, {kVK_Return, kCtrlCmd, true}},
    {"undo", Action::Undo, {kVK_ANSI_Comma, kCtrlCmd, true}},
    {"redo", Action::Redo, {kVK_ANSI_Period, kCtrlCmd, true}},
    {"restoreSnapshot", Action::RestoreSnapshot,
     {kModifierChordKeycode, kCGEventFlagMaskControl | kCGEventFlagMaskAlternate | kCGEventFlagMaskShift | kLeftShiftMask, true}},
};

bool modifiersMatch(CGEventFlags held, CGEventFlags wanted) {
    if ((held & kModifierMask) != (wanted & kModifierMask)) return false;
    CGEventFlags side = wanted & kShiftSideMask;
    return !side || (held & kShiftSideMask) == side;
}

const char *actionName(Action action) {
    for (const auto& a : kActions) {
        if (a.action == action) return a.name;
    }
    return "unknown";
}

CGEventFlags parseModifierList(NSArray *mods) {
    const CGEventFlags ctrl = kCGEventFlagMaskControl;
    const CGEventFlags opt = kCGEventFlagMaskAlternate;
    const CGEventFlags cmd = kCGEventFlagMaskCommand;
    const CGEventFlags shift = kCGEventFlagMaskShift;
    NSDictionary<NSString *, NSNumber *> *names = @{
        @"control": @(ctrl),
        @"ctrl": @(ctrl),
        @"option": @(opt),
        @"alt": @(opt),
        @"command": @(cmd),
        @"cmd": @(cmd),
        @"shift": @(shift),
        @"leftshift": @(shift | kLeftShiftMask),
        @"rightshift": @(shift | kRightShiftMask),
    };
    CGEventFlags flags = 0;
    for (id m in mods) {
        if ([m isKindOfClass:[NSString class]]) {
            flags |= names[[m lowercaseString]].unsignedLongLongValue;
        }
    }
    return flags;
}

AppConfig parseAppConfigJSON(NSData *data) {
    AppConfig config;
    for (const auto& a : kActions) {
        config.keybindings[a.action] = a.key;
    }
    config.pickerEnabled = true;
    config.pickerModifiers = kDefaultPickerModifiers;

    NSDictionary *root = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if ([root isKindOfClass:[NSDictionary class]]) {
        NSDictionary *picker = root[@"windowPicker"];
        if ([picker isKindOfClass:[NSDictionary class]]) {
            if ([picker[@"enabled"] isKindOfClass:[NSNumber class]]) {
                config.pickerEnabled = [picker[@"enabled"] boolValue];
            }
            if ([picker[@"modifiers"] isKindOfClass:[NSArray class]]) {
                CGEventFlags parsed = parseModifierList(picker[@"modifiers"]);
                if (parsed) config.pickerModifiers = parsed;
            }
        }

        NSArray *snapshots = root[@"snapshots"];
        if ([snapshots isKindOfClass:[NSArray class]] && [snapshots.firstObject isKindOfClass:[NSDictionary class]]) {
            config.snapshot = parseSnapshot(((NSDictionary *)snapshots.firstObject)[@"windows"]);
        }

        NSDictionary *keys = root[@"keybindings"];
        if ([keys isKindOfClass:[NSDictionary class]]) {
            for (const auto& a : kActions) {
                NSDictionary *b = keys[@(a.name)];
                if (![b isKindOfClass:[NSDictionary class]]) continue;
                NSNumber *keycode = b[@"keycode"];
                NSNumber *enabled = b[@"enabled"];
                NSArray *mods = b[@"modifiers"];
                if (![keycode isKindOfClass:[NSNumber class]] || ![mods isKindOfClass:[NSArray class]]) continue;
                bool on = ![enabled isKindOfClass:[NSNumber class]] || enabled.boolValue;
                config.keybindings[a.action] = {keycode.intValue, parseModifierList(mods), on};
            }
        }
    } else if (data) {
        os_log(configLog(), "Cannot read config.json, using defaults");
    }

    return config;
}

static NSString *configDirectory() {
    return [NSHomeDirectory() stringByAppendingPathComponent:@".config/windowresizer"];
}

static NSString *configPath() {
    return [configDirectory() stringByAppendingPathComponent:@"config.json"];
}

AppConfig loadAppConfig() {
    AppConfig config = parseAppConfigJSON([NSData dataWithContentsOfFile:configPath()]);
    os_log(configLog(), "Config loaded: picker %{public}s, snapshot of %zu windows",
           config.pickerEnabled ? "on" : "off", config.snapshot.size());
    return config;
}

static FSEventStreamRef g_configStream = nullptr;
static void (^g_onConfigChange)(void) = nil;

static void configDirectoryChanged(ConstFSEventStreamRef, void *, size_t, void *paths,
                                   const FSEventStreamEventFlags[], const FSEventStreamEventId[]) {
    for (NSString *path in (__bridge NSArray *)paths) {
        if ([path.lastPathComponent isEqualToString:@"config.json"]) {
            if (g_onConfigChange) g_onConfigChange();
            return;
        }
    }
}

void startConfigWatcher(void (^onChange)(void)) {
    g_onConfigChange = [onChange copy];
    NSString *dir = configDirectory();
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];

    // Watch the directory rather than the file so atomic renames and initial creation trigger reloads.
    g_configStream = FSEventStreamCreate(
        nullptr, configDirectoryChanged, nullptr, (__bridge CFArrayRef)@[dir],
        kFSEventStreamEventIdSinceNow, 0.2,
        kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes);
    if (!g_configStream) {
        os_log(configLog(), "Cannot watch %{public}@", dir);
        return;
    }
    FSEventStreamSetDispatchQueue(g_configStream, dispatch_get_main_queue());
    FSEventStreamStart(g_configStream);
}
