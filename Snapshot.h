// Snapshot.h - save where the windows on screen are, and put them back later.
//
// Windows don't keep an identity across restarts, so a snapshot describes them
// (app, title, frame, display) and restoring matches those descriptions to the
// windows that exist now, as well as it can.
#ifndef SNAPSHOT_H
#define SNAPSHOT_H

#import <Foundation/Foundation.h>
#include "WindowResizer.h"

struct SnapshotWindow {
    std::string bundleID;
    std::string title;
    CGRect frame;         // Accessibility coordinates
    std::string display;  // DisplayInfo::uuid
    CGRect displayFrame;  // that display's visible area when the snapshot was taken
};

using Snapshot = std::vector<SnapshotWindow>;  // front to back

// The windows you can see now (current Space, not fully covered by others),
// front to back, at most 20, as a JSON array: the "windows" of a snapshot in
// the config. nil if there are none.
NSString *captureSnapshotJSON();

// A snapshot's "windows" array from the config. Entries it can't read are skipped.
Snapshot parseSnapshot(id windows);

// Where each saved window's best match should go, front to back. Saved windows
// with no match (app not running, fewer windows than saved) are left out, and
// windows that weren't saved aren't touched.
std::vector<WindowState> snapshotTargets(const Snapshot& snapshot);

#endif
