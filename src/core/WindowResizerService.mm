#import <Cocoa/Cocoa.h>
#import <Carbon/Carbon.h>
#include <vector>
#include <os/log.h>
#include "WindowResizerService.h"
#include "Config.h"
#include "WindowActions.h"
#include "WindowCarousel.h"

static os_log_t serviceLog() {
    static os_log_t log = os_log_create("com.windowresizer.app", "service");
    return log;
}

static constexpr int kDigitKeycodes[9] = {
    kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
    kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9,
};
static constexpr UInt32 kDigitHotKeyBase = 100;
static constexpr uint64_t kTrustRetryIntervalNs = 2 * NSEC_PER_SEC;

static AppConfig g_config;
static WindowCarousel *g_carousel = nil;
static bool g_paused = false;
static std::vector<EventHotKeyRef> g_hotKeys;
static CFMachPortRef g_pickerTap = nullptr;
static bool g_pickerKeysReleased = false;
static bool g_pickerClosedByChord = false;
static CGEventFlags g_chordHeld = 0;
static double g_chordStart = 0;

static void requestScreenCaptureIfNeeded() {
    static bool asked = false;
    if (asked || !g_config.pickerEnabled || CGPreflightScreenCaptureAccess()) return;
    asked = true;
    os_log(serviceLog(), "Requesting Screen Recording permission for window previews");
    dispatch_async(dispatch_get_main_queue(), ^{ CGRequestScreenCaptureAccess(); });
}

static bool pickerModifiersHeld(CGEventFlags flags) {
    return g_config.pickerEnabled && g_config.pickerModifiers && modifiersMatch(flags, g_config.pickerModifiers);
}

static OSStatus hotKeyPressed(EventHandlerCallRef, EventRef event, void *) {
    EventHotKeyID id;
    GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, nullptr, sizeof id, nullptr, &id);
    [g_carousel hide];
    if (id.id < kDigitHotKeyBase) {
        runAction((Action)id.id, g_config.snapshot);
    } else if (Window target = recentWindow((int)(id.id - kDigitHotKeyBase))) {
        pickWindows({target});
    } else {
        NSBeep();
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
        UInt32 mods = (flags & kCGEventFlagMaskControl ? controlKey : 0) |
                      (flags & kCGEventFlagMaskAlternate ? optionKey : 0) |
                      (flags & kCGEventFlagMaskCommand ? cmdKey : 0) |
                      (flags & kCGEventFlagMaskShift ? shiftKey : 0);
        EventHotKeyRef ref = nullptr;
        if (RegisterEventHotKey(keycode, mods, {'WRsz', id}, GetApplicationEventTarget(), 0, &ref) == noErr) {
            g_hotKeys.push_back(ref);
        } else {
            os_log(serviceLog(), "Hotkey conflict: keycode %d modifiers 0x%llx", keycode, (unsigned long long)flags);
        }
    };

    for (const auto& [action, kb] : g_config.keybindings) {
        if (kb.enabled && kb.keycode >= 0) {
            add(kb.keycode, kb.modifiers, (UInt32)action);
        }
    }
    if (g_config.pickerEnabled) {
        for (UInt32 d = 1; d <= 9; d++) {
            add(kDigitKeycodes[d - 1], g_config.pickerModifiers, kDigitHotKeyBase + d);
        }
    }
}

static void reloadConfig() {
    g_config = loadAppConfig();
    registerHotKeys();
}

static bool handleCarouselKey(int keycode, CGEventFlags flags, bool autorepeat) {
    switch (keycode) {
        case kVK_LeftArrow: [g_carousel moveApp:-1]; return true;
        case kVK_RightArrow: [g_carousel moveApp:+1]; return true;
        case kVK_UpArrow: [g_carousel moveWindow:-1]; return true;
        case kVK_DownArrow: [g_carousel moveWindow:+1]; return true;
        case kVK_Tab: [g_carousel moveApp:(flags & kCGEventFlagMaskShift) ? -1 : +1]; return true;
        case kVK_Space:
            if (!autorepeat) [g_carousel toggleMark];
            return true;
        case kVK_Return:
        case kVK_ANSI_KeypadEnter:
            if (!autorepeat) [g_carousel confirm];
            return true;
        case kVK_Escape: [g_carousel hide]; return true;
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
        int keycode = (int)CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);
        if (handleCarouselKey(keycode, flags, autorepeat)) return nullptr;
        [g_carousel hide];
    } else if (![g_carousel containsGlobalPoint:CGEventGetLocation(event)]) {
        [g_carousel hide];
    }
    return event;
}

static void pickerVisibilityChanged(BOOL visible) {
    if (visible && !g_pickerTap) {
        CGEventMask mask = CGEventMaskBit(kCGEventKeyDown) |
                           CGEventMaskBit(kCGEventLeftMouseDown) |
                           CGEventMaskBit(kCGEventRightMouseDown);
        g_pickerTap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault,
                                       mask, pickerTapCallback, nullptr);
        if (!g_pickerTap) return;
        CFRunLoopSourceRef source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, g_pickerTap, 0);
        CFRunLoopAddSource(CFRunLoopGetMain(), source, kCFRunLoopCommonModes);
        CFRelease(source);
    } else if (!visible && g_pickerTap) {
        // Defer invalidation so the tap is not destroyed while executing its own callback.
        CFMachPortRef tap = g_pickerTap;
        g_pickerTap = nullptr;
        CGEventTapEnable(tap, false);
        dispatch_async(dispatch_get_main_queue(), ^{
            CFMachPortInvalidate(tap);
            CFRelease(tap);
        });
    }
}

static bool eventHappenedSince(CGEventType type, double time) {
    return NSProcessInfo.processInfo.systemUptime -
               CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateHIDSystemState, type) > time;
}

static void chordModifiersChanged(CGEventFlags flags, double time) {
    if (flags & kModifierMask) {
        if (!g_chordHeld) g_chordStart = time;
        g_chordHeld |= flags & (kModifierMask | kShiftSideMask);
        return;
    }
    CGEventFlags chord = g_chordHeld;
    g_chordHeld = 0;
    if (!chord) return;

    bool interrupted = eventHappenedSince(kCGEventKeyDown, g_chordStart) ||
                       eventHappenedSince(kCGEventLeftMouseDown, g_chordStart) ||
                       eventHappenedSince(kCGEventRightMouseDown, g_chordStart);
    if (!interrupted) {
        for (const auto& [action, kb] : g_config.keybindings) {
            if (kb.enabled && kb.keycode < 0 && modifiersMatch(chord, kb.modifiers)) {
                runAction(action, g_config.snapshot);
                return;
            }
        }
    }
    os_log_debug(serviceLog(), "Chord released: 0x%llx (%{public}s)", (unsigned long long)chord,
                 interrupted ? "interrupted" : "unbound");
}

static void modifiersChanged(NSEvent *event) {
    if (g_paused) return;
    CGEventFlags flags = (CGEventFlags)event.modifierFlags;
    CGEventFlags mods = flags & kModifierMask;
    chordModifiersChanged(flags, event.timestamp);

    if (!g_carousel.visible) {
        if (mods == 0) g_pickerClosedByChord = false;
        if (pickerModifiersHeld(flags) && !g_pickerClosedByChord) {
            requestScreenCaptureIfNeeded();
            [g_carousel show];
            g_pickerKeysReleased = false;
        }
        return;
    }

    if (mods == 0) {
        g_pickerKeysReleased = true;
        return;
    }

    auto resizeIt = g_config.keybindings.find(Action::ResizeLeft);
    CGEventFlags closeMods = resizeIt != g_config.keybindings.end() ? resizeIt->second.modifiers : 0;
    if (g_pickerKeysReleased && (pickerModifiersHeld(flags) || (closeMods && (mods & closeMods) == closeMods))) {
        [g_carousel hide];
        g_pickerClosedByChord = true;
    }
}

static void startWhenTrusted() {
    static bool prompted = false;
    if (!AXIsProcessTrusted()) {
        if (!prompted) {
            prompted = true;
            os_log(serviceLog(), "Waiting for Accessibility permission");
            AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{(__bridge NSString *)kAXTrustedCheckOptionPrompt: @YES});
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kTrustRetryIntervalNs), dispatch_get_main_queue(), ^{
            startWhenTrusted();
        });
        return;
    }

    [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskFlagsChanged handler:^(NSEvent *e) {
        modifiersChanged(e);
    }];
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskFlagsChanged handler:^NSEvent *(NSEvent *e) {
        modifiersChanged(e);
        return e;
    }];

    if (NSRunningApplication *front = [[NSWorkspace sharedWorkspace] frontmostApplication]) {
        followApp(front.processIdentifier);
    }
    os_log(serviceLog(), "WindowResizer started");
}

void WindowResizerServiceStart(void) {
    static bool started = false;
    if (started) return;
    started = true;

    if (AXUIElementRef systemWide = AXUIElementCreateSystemWide()) {
        AXUIElementSetMessagingTimeout(systemWide, 1.0);
        CFRelease(systemWide);
    }

    g_carousel = [[WindowCarousel alloc] init];
    g_carousel.onPick = ^(const std::vector<Window>& windows) { pickWindows(windows); };
    g_carousel.onVisibilityChange = ^(BOOL visible) { pickerVisibilityChanged(visible); };

    reloadConfig();
    startConfigWatcher(^{ reloadConfig(); });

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

bool WindowResizerServiceIsAccessibilityTrusted(void) {
    return AXIsProcessTrusted();
}

char *WindowResizerServiceCaptureSnapshot(void) {
    if (!AXIsProcessTrusted()) return nullptr;
    NSString *json = captureSnapshotJSON();
    os_log(serviceLog(), "Snapshot: %{public}s", json ? "taken" : "no windows on screen");
    return json ? strdup(json.UTF8String) : nullptr;
}
