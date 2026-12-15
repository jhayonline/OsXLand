import Cocoa

final class WindowStateCache {
    var cachedWindows: [CGWindowID: HyprWindow] = [:]

    var tiledPositions: [CGWindowID: CGRect] = [:]

    var hiddenWindowIDs: Set<CGWindowID> = []

    var originalFrames: [CGWindowID: CGRect] = [:]

    var windowOwners: [CGWindowID: pid_t] = [:]

    var floatingWindowIDs: Set<CGWindowID> = []

    var popupWindowIDs: Set<CGWindowID> = []

    var filePanelWindowIDs: Set<CGWindowID> = []

    func setFloating(_ floating: Bool, window: HyprWindow) {
        if floating {
            floatingWindowIDs.insert(window.windowID)
        } else {
            floatingWindowIDs.remove(window.windowID)
        }
        window.isFloating = floating
    }

    func stampFloating(_ windows: [HyprWindow]) {
        for window in windows where floatingWindowIDs.contains(window.windowID) {
            window.isFloating = true
        }
    }

    var reservedHiddenWindowIDs: Set<CGWindowID> = []

    var knownWindowIDs: Set<CGWindowID> = []

    @discardableResult
    func adoptRecreatedWindows(from walk: [HyprWindow]) -> Set<CGWindowID> {
        var replaced: Set<CGWindowID> = []
        for window in walk {
            guard let old = cachedWindows[window.windowID], old.wasRecreated(as: window) else { continue }
            window.inheritMirrors(from: old)
            cachedWindows[window.windowID] = window
            replaced.insert(window.windowID)
        }
        return replaced
    }

    func forget(_ id: CGWindowID) {
        cachedWindows.removeValue(forKey: id)
        tiledPositions.removeValue(forKey: id)
        hiddenWindowIDs.remove(id)
        reservedHiddenWindowIDs.remove(id)
        originalFrames.removeValue(forKey: id)
        windowOwners.removeValue(forKey: id)
        floatingWindowIDs.remove(id)
        popupWindowIDs.remove(id)
        filePanelWindowIDs.remove(id)
        knownWindowIDs.remove(id)
    }
}
