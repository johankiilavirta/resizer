#pragma once

#import <Foundation/Foundation.h>
#include <ApplicationServices/ApplicationServices.h>
#include <IOKit/hidsystem/IOLLEvent.h>
#include <map>
#include "Snapshot.h"

enum class Action : uint32_t {
    ResizeLeft = 1,
    ResizeRight,
    SplitSideBySide,
    SplitStacked,
    Hide,
    Unhide,
    HideAll,
    Fullscreen,
    Undo,
    Redo,
    RestoreSnapshot,
};

struct Keybinding {
    int keycode;
    CGEventFlags modifiers;
    bool enabled = true;
};

struct AppConfig {
    std::map<Action, Keybinding> keybindings;
    bool pickerEnabled = true;
    CGEventFlags pickerModifiers = 0;
    Snapshot snapshot;
};

constexpr int kModifierChordKeycode = -1;
constexpr CGEventFlags kModifierMask =
    kCGEventFlagMaskControl | kCGEventFlagMaskCommand | kCGEventFlagMaskAlternate | kCGEventFlagMaskShift;
constexpr CGEventFlags kLeftShiftMask = NX_DEVICELSHIFTKEYMASK;
constexpr CGEventFlags kRightShiftMask = NX_DEVICERSHIFTKEYMASK;
constexpr CGEventFlags kShiftSideMask = kLeftShiftMask | kRightShiftMask;

bool modifiersMatch(CGEventFlags held, CGEventFlags wanted);
const char *actionName(Action action);
CGEventFlags parseModifierList(NSArray *mods);
AppConfig parseAppConfigJSON(NSData *data);

AppConfig loadAppConfig();
void startConfigWatcher(void (^onChange)(void));
