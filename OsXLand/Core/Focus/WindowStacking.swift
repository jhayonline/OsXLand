import Cocoa

struct StackedWindow: Equatable {
    let windowID: CGWindowID
    let ownerPID: pid_t
    let layer: Int
    let bounds: CGRect?
    let alpha: CGFloat

    init(windowID: CGWindowID, ownerPID: pid_t, layer: Int = 0,
         bounds: CGRect?, alpha: CGFloat = 1) {
        self.windowID = windowID
        self.ownerPID = ownerPID
        self.layer = layer
        self.bounds = bounds
        self.alpha = alpha
    }

    init?(info: [String: Any]) {
        guard let number = Self.int(info[kCGWindowNumber as String]) else { return nil }
        windowID = CGWindowID(truncatingIfNeeded: number)
        ownerPID = pid_t(truncatingIfNeeded: Self.int(info[kCGWindowOwnerPID as String]) ?? 0)
        layer = Self.int(info[kCGWindowLayer as String]) ?? 0
        if let raw = info[kCGWindowBounds as String] as? NSDictionary {
            bounds = CGRect(dictionaryRepresentation: raw as CFDictionary)
        } else {
            bounds = nil
        }
        alpha = (info[kCGWindowAlpha as String] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 1
    }

    private static func int(_ value: Any?) -> Int? {
        switch value {
        case let v as Int: return v
        case let v as UInt32: return Int(v)
        case let v as Int32: return Int(v)
        case let v as NSNumber: return v.intValue
        default: return nil
        }
    }

    var isVisible: Bool {
        guard alpha > 0.01, let bounds else { return false }
        return bounds.width > 1 && bounds.height > 1
    }
}

enum WindowStacking {
    static let dockLayer = Int(CGWindowLevelForKey(.dockWindow))
    static let mainMenuLayer = Int(CGWindowLevelForKey(.mainMenuWindow))
    static let statusLayer = Int(CGWindowLevelForKey(.statusWindow))
    static let popUpMenuLayer = Int(CGWindowLevelForKey(.popUpMenuWindow))
    static let screenSaverLayer = Int(CGWindowLevelForKey(.screenSaverWindow))
    static let floatingLayer = Int(CGWindowLevelForKey(.floatingWindow))

    static func isFloaterLayer(_ layer: Int) -> Bool {
        layer == 0 || layer == floatingLayer
    }

    static let popupLayers = popUpMenuLayer..<screenSaverLayer

    static func onScreen() -> [StackedWindow]? {
        guard let raw = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]] else { return nil }
        return decode(raw)
    }

    static func onScreenIDs() -> [CGWindowID]? {
        guard let create = listCreate,
              let array = create(CGWindowListOption([.optionOnScreenOnly, .excludeDesktopElements]).rawValue,
                                 kCGNullWindowID)?.takeRetainedValue() else { return nil }
        return (0..<CFArrayGetCount(array)).map {
            CGWindowID(truncatingIfNeeded: UInt(bitPattern: CFArrayGetValueAtIndex(array, $0)))
        }
    }

    private typealias ListCreate = @convention(c) (UInt32, CGWindowID) -> Unmanaged<CFArray>?
    private static let listCreate: ListCreate? = {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreate")
            .map { unsafeBitCast($0, to: ListCreate.self) }
    }()

    static func describe(_ ids: [CGWindowID]) -> [StackedWindow] {
        var pointers = ids.filter { $0 != 0 }.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        guard !pointers.isEmpty,
              let array = CFArrayCreate(kCFAllocatorDefault, &pointers, pointers.count, nil),
              let list = CGWindowListCreateDescriptionFromArray(array) as? [[String: Any]] else { return [] }
        return decode(list)
    }

    static func bounds(of id: CGWindowID) -> CGRect? {
        var id = UnsafeRawPointer(bitPattern: UInt(id))
        guard let ids = CFArrayCreate(kCFAllocatorDefault, &id, 1, nil),
              let list = CGWindowListCreateDescriptionFromArray(ids) as? [[String: Any]],
              let raw = list.first?[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: raw as CFDictionary)
    }

    static func layers(of ids: [CGWindowID]) -> [CGWindowID: Int] {
        var out: [CGWindowID: Int] = [:]
        for window in describe(ids) { out[window.windowID] = window.layer }
        return out
    }

    static func decode(_ raw: [[String: Any]]) -> [StackedWindow] {
        raw.compactMap(StackedWindow.init(info:))
    }

    static func isOrderedOut(_ id: CGWindowID, besideAnotherOf pid: pid_t) -> Bool {
        guard let raw = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return false }
        return isOrderedOut(id, besideAnotherOf: pid, in: raw)
    }

    static func isOrderedOut(_ id: CGWindowID, besideAnotherOf pid: pid_t, in raw: [[String: Any]]) -> Bool {
        var found = false, another = false
        for info in raw where (info[kCGWindowIsOnscreen as String] as? Bool) != true {
            guard let window = StackedWindow(info: info), window.ownerPID == pid, window.layer == 0 else { continue }
            if window.windowID == id {
                found = true
            } else if let bounds = window.bounds, bounds.width >= 100, bounds.height >= 100 {
                another = true
            }
        }
        return found && another
    }

    static func openPopup(in windows: [StackedWindow], frontmostPID: pid_t?,
                          ownPID: pid_t) -> StackedWindow? {
        openPopups(in: windows, frontmostPID: frontmostPID, ownPID: ownPID).first
    }

    static func openPopups(in windows: [StackedWindow], frontmostPID: pid_t?,
                           ownPID: pid_t) -> [StackedWindow] {
        guard let frontmostPID, frontmostPID != ownPID else { return [] }
        return windows.filter {
            $0.ownerPID == frontmostPID && popupLayers.contains($0.layer) && $0.isVisible
        }
    }

    static func isAppRaisedLayer(_ layer: Int) -> Bool {
        layer > 0 && layer < screenSaverLayer
            && layer != dockLayer && layer != mainMenuLayer && layer != statusLayer
    }

    enum Hit: Equatable {
        case window(CGWindowID)
        case blocked(StackedWindow)
        case none
    }

    static func hitTest(_ point: CGPoint, in windows: [StackedWindow],
                        frontmostPID: pid_t?, ownPID: pid_t,
                        managedFloaters: Set<CGWindowID> = [],
                        mouseTarget: ((CGPoint) -> CGWindowID)? = nil) -> Hit {
        for (index, window) in windows.enumerated() {
            guard window.ownerPID != ownPID, window.alpha > 0.01,
                  let bounds = window.bounds, bounds.contains(point) else { continue }
            if window.layer == 0 {
                return window.windowID == 0 ? .none : .window(window.windowID)
            }
            if window.layer == floatingLayer, managedFloaters.contains(window.windowID) {
                return .window(window.windowID)
            }
            if let frontmostPID, window.ownerPID == frontmostPID,
               isAppRaisedLayer(window.layer) {
                if let target = mouseTarget?(point),
                   windows[(index + 1)...].contains(where: { $0.windowID == target }) {
                    continue
                }
                return .blocked(window)
            }
        }
        return .none
    }

    static func ownWindow(at point: CGPoint, in windows: [StackedWindow], ownPID: pid_t,
                          mouseTarget: ((CGPoint) -> CGWindowID)?) -> StackedWindow? {
        guard let mouseTarget,
              windows.contains(where: {
                  $0.ownerPID == ownPID && $0.alpha > 0.01 && ($0.bounds?.contains(point) ?? false)
              }) else { return nil }
        let target = mouseTarget(point)
        return windows.first { $0.windowID == target && $0.ownerPID == ownPID }
    }

    static func pressedFloater(at point: CGPoint, in windows: [StackedWindow],
                               floaterIDs: Set<CGWindowID>, frontmostPID: pid_t?, ownPID: pid_t,
                               mouseTarget: ((CGPoint) -> CGWindowID)? = nil)
        -> (id: CGWindowID, frame: CGRect)? {
        guard case .window(let id) = hitTest(point, in: windows, frontmostPID: frontmostPID,
                                             ownPID: ownPID, managedFloaters: floaterIDs,
                                             mouseTarget: mouseTarget),
              floaterIDs.contains(id),
              let frame = windows.first(where: { $0.windowID == id })?.bounds else { return nil }
        return (id, frame)
    }

    static let minOverlap: CGFloat = 4

    static func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
        let shared = a.intersection(b)
        return !shared.isNull && shared.width >= minOverlap && shared.height >= minOverlap
    }

    static func floaters(above target: CGWindowID, among floaterIDs: Set<CGWindowID>,
                         in windows: [StackedWindow]) -> [StackedWindow] {
        guard let targetIndex = windows.firstIndex(where: { $0.windowID == target }),
              let targetFrame = windows[targetIndex].bounds else { return [] }
        return windows[..<targetIndex].filter {
            floaterIDs.contains($0.windowID) && isFloaterLayer($0.layer)
                && ($0.bounds.map { overlaps($0, targetFrame) } ?? false)
        }
    }

    static func floaters(below target: CGWindowID, among floaterIDs: Set<CGWindowID>,
                         in windows: [StackedWindow]) -> [StackedWindow] {
        guard let targetIndex = windows.firstIndex(where: { $0.windowID == target }),
              let targetFrame = windows[targetIndex].bounds else { return [] }
        return windows[(targetIndex + 1)...].filter {
            floaterIDs.contains($0.windowID) && isFloaterLayer($0.layer) && $0.isVisible
                && ($0.bounds.map { overlaps($0, targetFrame) } ?? false)
        }
    }

    static func occluders(ofFloaters floaterFrames: [CGWindowID: CGRect],
                          covers: [CGWindowID: CGRect],
                          in windows: [StackedWindow]) -> [CGWindowID: [CGRect]] {
        var depth: [CGWindowID: (index: Int, layer: Int)] = [:]
        for (index, window) in windows.enumerated()
        where isFloaterLayer(window.layer) && depth[window.windowID] == nil {
            depth[window.windowID] = (index, window.layer)
        }
        var result: [CGWindowID: [CGRect]] = [:]
        for (floater, frame) in floaterFrames {
            guard let entry = depth[floater], entry.layer == 0 else { continue }
            let floaterDepth = entry.index
            let above = covers.compactMap { id, rect -> (Int, CGRect)? in
                guard id != floater, let cover = depth[id], cover.layer == 0,
                      cover.index < floaterDepth,
                      !rect.intersection(frame).isEmpty else { return nil }
                return (cover.index, rect)
            }
            if !above.isEmpty {
                result[floater] = above.sorted { $0.0 < $1.0 }.map(\.1)
            }
        }
        return result
    }

    static func subtract(_ cover: CGRect, from rect: CGRect) -> [CGRect] {
        let hole = rect.intersection(cover)
        guard !hole.isNull, hole.width > 0, hole.height > 0 else { return [rect] }
        var strips: [CGRect] = []
        if hole.minY > rect.minY {
            strips.append(CGRect(x: rect.minX, y: rect.minY,
                                 width: rect.width, height: hole.minY - rect.minY))
        }
        if hole.maxY < rect.maxY {
            strips.append(CGRect(x: rect.minX, y: hole.maxY,
                                 width: rect.width, height: rect.maxY - hole.maxY))
        }
        if hole.minX > rect.minX {
            strips.append(CGRect(x: rect.minX, y: hole.minY,
                                 width: hole.minX - rect.minX, height: hole.height))
        }
        if hole.maxX < rect.maxX {
            strips.append(CGRect(x: hole.maxX, y: hole.minY,
                                 width: rect.maxX - hole.maxX, height: hole.height))
        }
        return strips
    }
}
