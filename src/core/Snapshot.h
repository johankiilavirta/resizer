#ifndef SNAPSHOT_H
#define SNAPSHOT_H

#import <Foundation/Foundation.h>
#include <map>
#include <string>
#include <vector>
#include "WindowResizer.h"

struct SnapshotWindow {
    std::string bundleID;
    std::string title;
    CGRect frame;
    std::string display;
    CGRect displayFrame;
};

using Snapshot = std::vector<SnapshotWindow>;

std::vector<CGRect> subtractRect(const std::vector<CGRect>& pieces, CGRect cover);
bool isFrameCovered(CGRect frame, const std::vector<CGRect>& inFront, const std::vector<DisplayInfo>& screens);
CGRect snapshotTargetFrame(const SnapshotWindow& s, const std::vector<DisplayInfo>& now);
double titleSimilarity(const std::string& a, const std::string& b);
std::vector<int> matchSnapshotWindows(const Snapshot& snapshot,
                                      const std::map<std::string, std::vector<std::string>>& openTitlesByApp);

NSString *captureSnapshotJSON();
Snapshot parseSnapshot(id windows);
std::vector<WindowState> snapshotTargets(const Snapshot& snapshot);

#endif
