import AppKit
import Foundation

private let kMaxSnapshotWindows = 20
private let kMaxOnScreenWindows = 100
private let kMinVisibleStripPx: CGFloat = 4.0

func subtractRect(_ pieces: [CGRect], cover: CGRect) -> [CGRect] {
    var result: [CGRect] = []
    for r in pieces {
        let hit = r.intersection(cover)
        if hit.isNull || hit.width <= 0 || hit.height <= 0 {
            result.append(r)
            continue
        }
        let parts = [
            CGRect(x: r.origin.x, y: r.origin.y, width: r.width, height: hit.minY - r.origin.y),
            CGRect(x: r.origin.x, y: hit.maxY, width: r.width, height: r.maxY - hit.maxY),
            CGRect(x: r.origin.x, y: hit.origin.y, width: hit.minX - r.origin.x, height: hit.height),
            CGRect(x: hit.maxX, y: hit.origin.y, width: r.maxX - hit.maxX, height: hit.height),
        ]
        for p in parts where p.width >= kMinVisibleStripPx && p.height >= kMinVisibleStripPx {
            result.append(p)
        }
    }
    return result
}

func isFrameCovered(_ frame: CGRect, inFront: [CGRect], screens: [DisplayInfo]) -> Bool {
    var visible: [CGRect] = []
    for d in screens {
        let part = frame.intersection(d.visibleFrame)
        if !part.isNull && part.width >= kMinVisibleStripPx && part.height >= kMinVisibleStripPx {
            visible.append(part)
        }
    }
    for cover in inFront {
        if visible.isEmpty { break }
        visible = subtractRect(visible, cover: cover)
    }
    return visible.isEmpty
}

func captureSnapshot() -> [SnapshotWindow] {
    let onScreen = onScreenWindowsFrontToBack(limit: kMaxOnScreenWindows)
    var byPid: [pid_t: [Int]] = [:]
    for (idx, w) in onScreen.enumerated() {
        byPid[w.pid, default: []].append(idx)
    }
    var infos = Array<WindowInfo?>(repeating: nil, count: onScreen.count)
    for group in parallelMap(Array(byPid.values), { indices in indices.map { ($0, getWindowInfo(onScreen[$0])) } }) {
        for (idx, info) in group { infos[idx] = info }
    }

    var windows: [SnapshotWindow] = []
    let screens = displays()
    var inFront: [CGRect] = []
    for (idx, w) in onScreen.enumerated() {
        if windows.count >= kMaxSnapshotWindows { break }
        guard let info = infos[idx] else { continue }
        let covered = isFrameCovered(info.frame, inFront: inFront, screens: screens)
        inFront.append(info.frame)
        let app = runningApp(w.pid)
        guard let bundleID = app?.bundleIdentifier, !covered else { continue }
        let display = displayForWindowFrame(info.frame, in: screens)
        windows.append(SnapshotWindow(
            app: bundleID,
            appName: app?.localizedName ?? bundleID,
            title: info.title,
            frame: SnapshotRect(info.frame),
            display: display.uuid,
            displayFrame: SnapshotRect(display.visibleFrame)
        ))
    }
    return windows
}

private func mapRect(_ r: CGRect, from: CGRect?, to: CGRect) -> CGRect {
    guard let from, !from.isNull, from.width > 0, from.height > 0 else { return r }
    let sx = to.width / from.width
    let sy = to.height / from.height
    return CGRect(
        x: to.origin.x + (r.origin.x - from.origin.x) * sx,
        y: to.origin.y + (r.origin.y - from.origin.y) * sy,
        width: r.width * sx,
        height: r.height * sy
    )
}

func snapshotTargetFrame(_ s: SnapshotWindow, now: [DisplayInfo]) -> CGRect {
    let frame = s.frame.cgRect
    guard let primary = now.first else { return frame }
    let savedDisplayFrame = s.displayFrame?.cgRect
    if let match = now.first(where: { $0.uuid == s.display }) {
        return savedDisplayFrame == match.visibleFrame
            ? frame
            : mapRect(frame, from: savedDisplayFrame, to: match.visibleFrame)
    }
    return mapRect(frame, from: savedDisplayFrame, to: primary.visibleFrame)
}

private func titleWords(_ title: String) -> Set<String> {
    let separators = CharacterSet.alphanumerics.inverted
    return Set(title.lowercased().components(separatedBy: separators).filter { !$0.isEmpty })
}

func titleSimilarity(_ a: String, _ b: String) -> Double {
    let wa = titleWords(a)
    let wb = titleWords(b)
    guard !wa.isEmpty, !wb.isEmpty else { return 0 }
    let common = wa.intersection(wb).count
    return Double(common) / Double(wa.count + wb.count - common)
}

func matchSnapshotWindows(
    _ snapshot: [SnapshotWindow],
    openTitlesByApp: [String: [String]]
) -> [Int] {
    enum MatchPass: CaseIterable {
        case exactTitle, similarTitle, stackingOrder
        var minScore: Double {
            switch self {
            case .exactTitle: return 1.0
            case .similarTitle: return 0.5
            case .stackingOrder: return 0.0
            }
        }
    }

    var used: [String: [Bool]] = openTitlesByApp.mapValues { Array(repeating: false, count: $0.count) }
    var matched = Array(repeating: -1, count: snapshot.count)

    for pass in MatchPass.allCases {
        for i in snapshot.indices {
            if matched[i] >= 0 { continue }
            let bundleID = snapshot[i].app
            guard let titles = openTitlesByApp[bundleID] else { continue }

            var bestIndex = -1
            var bestScore = 0.0
            let savedTitle = snapshot[i].title

            for j in titles.indices {
                if used[bundleID]![j] { continue }
                let score: Double
                switch pass {
                case .exactTitle:
                    score = (!savedTitle.isEmpty && titles[j] == savedTitle) ? 1.0 : 0.0
                case .similarTitle:
                    score = titleSimilarity(titles[j], savedTitle)
                case .stackingOrder:
                    score = 1.0
                }
                if score >= pass.minScore && (bestIndex < 0 || score > bestScore) {
                    bestIndex = j
                    bestScore = score
                }
            }
            if bestIndex >= 0 {
                matched[i] = bestIndex
                used[bundleID]![bestIndex] = true
            }
        }
    }
    return matched
}

func snapshotTargets(_ snapshot: [SnapshotWindow]) -> [WindowState] {
    let apps = Set(snapshot.map(\.app))
    let running: [(bundleID: String, pid: pid_t)] = NSWorkspace.shared.runningApplications.compactMap { app in
        guard let id = app.bundleIdentifier, apps.contains(id) else { return nil }
        return (id, app.processIdentifier)
    }

    let found = parallelMap(running) { entry -> [(window: Window, title: String)] in
        windowsOfApp(entry.pid).map { w in
            (w, getWindowInfo(w)?.title ?? "")
        }
    }

    var windowsByApp: [String: [Window]] = [:]
    var titlesByApp: [String: [String]] = [:]
    for (entry, openWindows) in zip(running, found) {
        for item in openWindows {
            windowsByApp[entry.bundleID, default: []].append(item.window)
            titlesByApp[entry.bundleID, default: []].append(item.title)
        }
    }

    let matched = matchSnapshotWindows(snapshot, openTitlesByApp: titlesByApp)
    let now = displays()
    var targets: [WindowState] = []
    for i in snapshot.indices where matched[i] >= 0 {
        if let w = windowsByApp[snapshot[i].app]?[matched[i]] {
            targets.append(WindowState(
                window: w,
                frame: snapshotTargetFrame(snapshot[i], now: now),
                appHidden: false,
                minimized: false
            ))
        }
    }
    return targets
}
