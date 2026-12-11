import Cocoa

nonisolated struct ScrollCaptureSource: Sendable {
    let rect: CGRect
    let excludedWindowIDs: [CGWindowID]

    /// Finds the window ID and owning PID under the capture region center in one query.
    func targetAppPID() -> pid_t {
        let centerPoint = CGPoint(x: rect.midX, y: rect.midY)

        guard let windowList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]] else { return 0 }

        let excluded = Set(excludedWindowIDs)

        for info in windowList {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let boundsDict = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let winID = info[kCGWindowNumber as String] as? Int,
                  !excluded.contains(CGWindowID(winID))
            else { continue }

            let cgRect = CGRect(
                x: boundsDict["X"] ?? 0,
                y: boundsDict["Y"] ?? 0,
                width: boundsDict["Width"] ?? 0,
                height: boundsDict["Height"] ?? 0
            )
            guard cgRect.contains(centerPoint) else { continue }

            return info[kCGWindowOwnerPID as String] as? pid_t ?? 0
        }
        return 0
    }

    func capture() -> CGImage? {
        let excludeSet = Set(excludedWindowIDs)
        let imageOption: CGWindowImageOption = [.boundsIgnoreFraming, .bestResolution]

        if !excludeSet.isEmpty,
           let image = WindowListDisplaySnapshot.captureRegion(
               rect,
               excludingWindowIDs: excludeSet,
               imageOption: imageOption
           ) {
            return image
        }

        let listOption: CGWindowListOption = excludeSet.isEmpty ? [.optionOnScreenOnly] : [.optionOnScreenBelowWindow]
        let windowID = excludeSet.isEmpty ? kCGNullWindowID : lowestExcludedWindowID(in: excludeSet, fallback: excludedWindowIDs.last ?? kCGNullWindowID)

        guard let image = CGWindowListCreateImage(
            rect, listOption, windowID, imageOption
        ) else { return nil }

        return image
    }

    /// Returns the lowest (backmost) window ID in `excludeSet` according to front-to-back
    /// window server ordering, so `.optionOnScreenBelowWindow` excludes all own windows.
    private func lowestExcludedWindowID(in excludeSet: Set<CGWindowID>, fallback: CGWindowID) -> CGWindowID {
        if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] {
            var lowest: CGWindowID?
            for info in list {
                if let winID = info[kCGWindowNumber as String] as? Int, excludeSet.contains(CGWindowID(winID)) {
                    lowest = CGWindowID(winID)
                }
            }
            if let lowest { return lowest }
        }
        return fallback
    }

}
