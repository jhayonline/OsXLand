import CoreGraphics

struct GeometryLedger<Key: Hashable> {
    struct UnverifiedRecord: Equatable {
        var windowIDs: Set<CGWindowID>
        var insertedIDs: Set<CGWindowID>
        var restorationVerifiedThroughout: Bool
    }

    private var unverified: [Key: UnverifiedRecord] = [:]
    private var vacated: Set<Key> = []

    var unverifiedKeys: [Key] { Array(unverified.keys) }
    func isUnverified(_ key: Key) -> Bool { unverified[key] != nil }
    func unverifiedRecord(for key: Key) -> UnverifiedRecord? { unverified[key] }
    func isVacated(_ key: Key) -> Bool { vacated.contains(key) }

    mutating func noteVacated(_ key: Key) {
        vacated.insert(key)
    }

    mutating func clear(_ key: Key) {
        unverified.removeValue(forKey: key)
        vacated.remove(key)
    }

    mutating func mark(_ key: Key, windowIDs: Set<CGWindowID>,
                       insertedIDs: Set<CGWindowID>, restored: Bool) {
        if var existing = unverified[key] {
            existing.windowIDs.formUnion(windowIDs)
            existing.insertedIDs.formUnion(insertedIDs)
            existing.restorationVerifiedThroughout = existing.restorationVerifiedThroughout && restored
            unverified[key] = existing
            return
        }
        unverified[key] = UnverifiedRecord(windowIDs: windowIDs, insertedIDs: insertedIDs,
                                           restorationVerifiedThroughout: restored)
    }

    mutating func clearUnverifiedIfRestored(_ key: Key) -> Bool {
        guard let record = unverified[key] else { return true }
        guard record.restorationVerifiedThroughout else { return false }
        unverified.removeValue(forKey: key)
        return true
    }

    mutating func replaceWindowID(_ old: CGWindowID, with new: CGWindowID, in key: Key) {
        guard var record = unverified[key] else { return }
        if record.windowIDs.remove(old) != nil { record.windowIDs.insert(new) }
        if record.insertedIDs.remove(old) != nil { record.insertedIDs.insert(new) }
        unverified[key] = record
    }

    mutating func carry(from old: Key, to new: Key) {
        if let carried = unverified.removeValue(forKey: old) {
            mark(new, windowIDs: carried.windowIDs, insertedIDs: carried.insertedIDs,
                 restored: carried.restorationVerifiedThroughout)
        }
        if vacated.remove(old) != nil { vacated.insert(new) }
    }

    mutating func prune(keeping isLive: (Key) -> Bool) {
        unverified = unverified.filter { isLive($0.key) }
        vacated = vacated.filter(isLive)
    }
}
