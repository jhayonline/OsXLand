import Cocoa

enum MinSizeProvenance: String {
    case seeded, observed, appHint
}

struct FixedSize: Equatable, Codable {
    enum Axis: String, Codable { case width, height }
    let bundleID: String?
    let axis: Axis
    let length: CGFloat

    func matches(_ size: CGSize) -> Bool {
        abs((axis == .width ? size.width : size.height) - length) <= 1
    }
}

class MinSizeMemory {
    struct Entry: Equatable {
        var size: CGSize
        var provenance: MinSizeProvenance
    }

    private var known: [CGWindowID: Entry] = [:]
    private var appHints: [String: CGSize] = [:]
    private var carriedHintAxes: [CGWindowID: Set<FixedSize.Axis>] = [:]
    var declaredMinimum: (CGWindowID) -> CGSize? = { _ in nil }
    var declaresFixedSize: (CGWindowID) -> Bool = { _ in false }
    private var fixedWindows: [CGWindowID: FixedSize] = [:]
    private var fixedSuspects: [CGWindowID: FixedSize] = [:]
    private(set) var fixedAppHints: [FixedSize] = [] {
        didSet {
            if fixedAppHints != oldValue { onFixedAppHintsChanged?(fixedAppHints) }
        }
    }
    var onFixedAppHintsChanged: (([FixedSize]) -> Void)?
    static let fixedAppHintCap = 64

    func restoreFixedAppHints(_ hints: [FixedSize]) {
        fixedAppHints = Array(hints.filter { $0.bundleID != nil }.suffix(Self.fixedAppHintCap))
    }

    var snapshot: [CGWindowID: Entry] { known }

    func entry(for windowID: CGWindowID) -> Entry? { known[windowID] }

    func prime(_ windows: [HyprWindow]) {
        for window in windows {
            if let entry = known[window.windowID] {
                mirror(entry.provenance == .appHint ? capBorrowed(entry, of: window) : entry,
                       onto: window)
                continue
            }
            var candidate: Entry?
            if let bundleID = window.bundleID, !bundleID.isEmpty,
               let hint = appHints[bundleID], isUsable(hint) {
                candidate = Entry(size: capped(hint, for: window), provenance: .appHint)
            } else if let seeded = window.observedMinSize, isUsable(seeded) {
                candidate = Entry(size: seeded, provenance: window.minSizeProvenance)
            }
            guard let entry = candidate else { continue }
            known[window.windowID] = entry
            mirror(entry, onto: window)
            hyprLog(.debug, .lifecycle, "min-size record: wid=\(window.windowID) "
                    + "old=none new=\(Self.text(entry.size)) axis=width+height "
                    + "source=\(entry.provenance.rawValue)")
        }
    }

    func forget(windowID: CGWindowID) {
        known.removeValue(forKey: windowID)
        carriedHintAxes.removeValue(forKey: windowID)
        fixedWindows.removeValue(forKey: windowID)
        fixedSuspects.removeValue(forKey: windowID)
    }

    func recordFixedSize(_ window: HyprWindow, axis: FixedSize.Axis, length: CGFloat,
                         target: CGSize, proven: Bool = true) {
        let bundleID = window.bundleID.flatMap { $0.isEmpty ? nil : $0 }
        let fixed = FixedSize(bundleID: bundleID, axis: axis, length: length)
        if !proven {
            let earlier = fixedSuspects.updateValue(fixed, forKey: window.windowID)
            guard let earlier, earlier.axis == axis, abs(earlier.length - length) <= 1 else {
                hyprLog(.debug, .tiling, "fixed-size suspect: wid=\(window.windowID) "
                        + "axis=\(axis.rawValue) length=\(String(format: "%g", Double(length)))")
                return
            }
        }
        fixedSuspects.removeValue(forKey: window.windowID)
        fixedWindows[window.windowID] = fixed
        if bundleID != nil {
            fixedAppHints = Array((fixedAppHints.filter { $0 != fixed } + [fixed])
                .suffix(Self.fixedAppHintCap))
        }
        hyprLog(.notice, .tiling, "fixed-size record: wid=\(window.windowID) "
                + "bundle=\(bundleID ?? "none") axis=\(axis.rawValue) "
                + "length=\(String(format: "%g", Double(length))) target=\(Self.text(target))")
    }

    func fixedSize(for window: HyprWindow) -> FixedSize? {
        if let own = fixedWindows[window.windowID] { return own }
        guard let bundleID = window.bundleID, !bundleID.isEmpty,
              let size = window.cachedFrame?.size else { return nil }
        return fixedAppHints.last { $0.bundleID == bundleID && $0.matches(size) }
    }

    func forgetFixedSize(_ window: HyprWindow) {
        fixedSuspects.removeValue(forKey: window.windowID)
        guard let fixed = fixedSize(for: window) else { return }
        fixedWindows.removeValue(forKey: window.windowID)
        fixedAppHints.removeAll { $0 == fixed }
    }

    func minimumSize(for window: HyprWindow?) -> CGSize {
        guard let window else { return .zero }
        return known[window.windowID]?.size ?? window.observedMinSize ?? .zero
    }

    @discardableResult
    func recordObserved(_ window: HyprWindow,
                        target: CGSize,
                        actual: CGSize,
                        widthConflict: Bool,
                        heightConflict: Bool,
                        phase: FrameSizingPhase,
                        sharedWithApp: Bool = true) -> Bool {
        let id = window.windowID
        let existing = known[id]
        let carried = carriedHintAxes[id] ?? []
        var own = CGSize.zero
        var hint = CGSize.zero
        switch existing?.provenance {
        case .observed?:
            own = existing?.size ?? .zero
            if carried.contains(.width) { hint.width = own.width; own.width = 0 }
            if carried.contains(.height) { hint.height = own.height; own.height = 0 }
        case .appHint?:
            hint = existing?.size ?? .zero
        default:
            break
        }
        let evidence = CGSize(
            width: widthConflict ? max(own.width, actual.width) : own.width,
            height: heightConflict ? max(own.height, actual.height) : own.height
        )
        let delta = TilingConfig.lowerMinSizeAcceptedDeltaPx
        var keep: Set<FixedSize.Axis> = []
        if evidence.width == 0, hint.width > 0, actual.width >= hint.width - delta { keep.insert(.width) }
        if evidence.height == 0, hint.height > 0, actual.height >= hint.height - delta { keep.insert(.height) }
        let updated = CGSize(width: keep.contains(.width) ? hint.width : evidence.width,
                             height: keep.contains(.height) ? hint.height : evidence.height)
        let axis = FrameReadbackPoller.axis(width: widthConflict, height: heightConflict)
        let old = existing.map { "\(Self.text($0.size)) source=\($0.provenance.rawValue)" } ?? "none"
        guard isUsable(updated) else {
            hyprLog(.debug, .lifecycle, "min-size record: wid=\(id) "
                    + "old=\(old) target=\(Self.text(target)) actual=\(Self.text(actual)) "
                    + "axis=\(axis) phase=\(phase.rawValue) source=readback refused=unusable")
            return false
        }
        let entry = Entry(size: updated, provenance: .observed)
        known[id] = entry
        carriedHintAxes[id] = keep.isEmpty ? nil : keep
        mirror(entry, onto: window)
        let filePanel = sharedWithApp && window.isFilePanel
        let fixedSize = sharedWithApp && !filePanel && declaresFixedSize(id)
        let shared = sharedWithApp && !filePanel && !fixedSize
        if shared { rememberAppHint(for: window, evidence) }
        hyprLog(.debug, .lifecycle, "min-size record: wid=\(id) "
                + "old=\(old) new=\(Self.text(updated)) target=\(Self.text(target)) "
                + "actual=\(Self.text(actual)) axis=\(axis) phase=\(phase.rawValue) "
                + "source=readback" + (shared ? "" : " shared=false")
                + (filePanel ? " filePanel=true" : "")
                + (fixedSize ? " fixedSize=true" : "")
                + (keep.isEmpty ? "" : " kept-hint=" + keep.map(\.rawValue).sorted().joined(separator: "+")))
        return true
    }

    func lowerIfAccepted(_ window: HyprWindow, actual: CGSize) {
        lowerAppHint(for: window, accepted: actual)
        guard let existing = known[window.windowID] else { return }
        let knownSize = existing.size
        guard actual.width < knownSize.width - TilingConfig.lowerMinSizeAcceptedDeltaPx
            || actual.height < knownSize.height - TilingConfig.lowerMinSizeAcceptedDeltaPx else { return }
        let updated = CGSize(width: min(knownSize.width, actual.width),
                             height: min(knownSize.height, actual.height))
        let axis = FrameReadbackPoller.axis(width: updated.width < knownSize.width,
                                            height: updated.height < knownSize.height)
        if isUsable(updated) {
            let entry = Entry(size: updated, provenance: existing.provenance)
            known[window.windowID] = entry
            mirror(entry, onto: window)
            hyprLog(.debug, .lifecycle, "min-size lower: wid=\(window.windowID) "
                    + "old=\(Self.text(knownSize)) new=\(Self.text(updated)) "
                    + "actual=\(Self.text(actual)) axis=\(axis) "
                    + "source=accepted was=\(existing.provenance.rawValue)")
        } else {
            known.removeValue(forKey: window.windowID)
            carriedHintAxes.removeValue(forKey: window.windowID)
            window.observedMinSize = nil
            window.minSizeProvenance = .seeded
            hyprLog(.debug, .lifecycle, "min-size lower: wid=\(window.windowID) "
                    + "old=\(Self.text(knownSize)) new=none "
                    + "actual=\(Self.text(actual)) axis=\(axis) "
                    + "source=accepted was=\(existing.provenance.rawValue)")
        }
    }

    func adoptOwnEvidence(_ window: HyprWindow, accepted: CGSize) {
        guard let existing = known[window.windowID], existing.provenance == .appHint else { return }
        let old = existing.size
        let updated = CGSize(width: old.width > 0 ? min(old.width, accepted.width) : 0,
                             height: old.height > 0 ? min(old.height, accepted.height) : 0)
        lowerAppHint(for: window, accepted: accepted)
        guard isUsable(updated) else {
            known.removeValue(forKey: window.windowID)
            window.observedMinSize = nil
            window.minSizeProvenance = .seeded
            return
        }
        let entry = Entry(size: updated, provenance: .observed)
        known[window.windowID] = entry
        mirror(entry, onto: window)
        hyprLog(.debug, .lifecycle, "min-size record: wid=\(window.windowID) "
                + "old=\(Self.text(old)) new=\(Self.text(updated)) "
                + "actual=\(Self.text(accepted)) source=own-measurement was=appHint")
    }

    private func lowerAppHint(for window: HyprWindow, accepted: CGSize) {
        guard let bundleID = window.bundleID, !bundleID.isEmpty,
              let existing = appHints[bundleID] else { return }
        let delta = TilingConfig.lowerMinSizeAcceptedDeltaPx
        let lowered = CGSize(
            width: accepted.width > 0 && accepted.width < existing.width - delta
                ? accepted.width : existing.width,
            height: accepted.height > 0 && accepted.height < existing.height - delta
                ? accepted.height : existing.height)
        guard lowered != existing else { return }
        if window.isFilePanel || declaresFixedSize(window.windowID) {
            hyprLog(.debug, .lifecycle, "min-size app hint: bundle=\(bundleID) "
                    + "old=\(Self.text(existing)) kept from=\(window.windowID) "
                    + "actual=\(Self.text(accepted)) source=accepted "
                    + (window.isFilePanel ? "filePanel=true" : "fixedSize=true"))
            return
        }
        if isUsable(lowered) {
            appHints[bundleID] = lowered
        } else {
            appHints.removeValue(forKey: bundleID)
        }
        hyprLog(.debug, .lifecycle, "min-size app hint: bundle=\(bundleID) "
                + "old=\(Self.text(existing)) new=\(isUsable(lowered) ? Self.text(lowered) : "none") "
                + "from=\(window.windowID) source=accepted")
    }

    private func rememberAppHint(for window: HyprWindow, _ size: CGSize) {
        guard let bundleID = window.bundleID, !bundleID.isEmpty else { return }
        let existing = appHints[bundleID] ?? .zero
        let raised = CGSize(width: max(existing.width, size.width),
                            height: max(existing.height, size.height))
        guard raised != existing else { return }
        appHints[bundleID] = raised
        hyprLog(.debug, .lifecycle, "min-size app hint: bundle=\(bundleID) "
                + "old=\(existing == .zero ? "none" : Self.text(existing)) "
                + "new=\(Self.text(raised)) from=\(window.windowID)")
    }

    private func capped(_ hint: CGSize, for window: HyprWindow) -> CGSize {
        guard let declared = declaredMinimum(window.windowID) else { return hint }
        return CGSize(width: declared.width > 1 ? min(hint.width, declared.width) : hint.width,
                      height: declared.height > 1 ? min(hint.height, declared.height) : hint.height)
    }

    private func capBorrowed(_ entry: Entry, of window: HyprWindow) -> Entry {
        let size = capped(entry.size, for: window)
        guard size != entry.size else { return entry }
        let lowered = Entry(size: size, provenance: .appHint)
        known[window.windowID] = lowered
        hyprLog(.notice, .lifecycle, "min-size app hint capped: wid=\(window.windowID) "
                + "old=\(Self.text(entry.size)) new=\(Self.text(size)) source=declared")
        return lowered
    }

    private func mirror(_ entry: Entry, onto window: HyprWindow) {
        window.observedMinSize = entry.size
        window.minSizeProvenance = entry.provenance
    }

    private static func text(_ size: CGSize) -> String {
        String(format: "%gx%g", Double(size.width), Double(size.height))
    }

    private func isUsable(_ size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite && (size.width > 0 || size.height > 0)
            && size.width < TilingConfig.usableMinSizeMaxPx
            && size.height < TilingConfig.usableMinSizeMaxPx
    }
}
