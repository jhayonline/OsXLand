import Foundation
import IOKit.hid
import IOKit.hidsystem

struct HIDKeyMapping: Codable, Equatable {
    let src: UInt64
    let dst: UInt64
}

struct HIDKeyboardMapping: Equatable {
    let id: UInt64
    let name: String
    let hasList: Bool
    var list: [HIDKeyMapping]? = nil
}

final class PendingOwnMappings {
    static let shared = PendingOwnMappings()
    private(set) var mappings: [UInt64: (name: String, list: [HIDKeyMapping])] = [:]

    var isEmpty: Bool { mappings.isEmpty }

    func keep(_ id: UInt64, name: String, list: [HIDKeyMapping]) {
        mappings[id] = (name, list)
    }

    func forget(_ id: UInt64) {
        mappings[id] = nil
    }
}

class KeyRemapper {
    static let heldDefaultsKey = "heldCapsLockKeyMappings"

    static func wantsRemap(_ key: SuperKey, enabled: Bool) -> Bool {
        key.usesCapsLockRemap && enabled
    }

    static func applySuperKey(_ key: SuperKey, enabled: Bool,
                             read: () -> Any? = KeyRemapper.readUserKeyMapping,
                             write: ([HIDKeyMapping]) -> Bool = KeyRemapper.writeUserKeyMapping,
                             defaults: UserDefaults = .standard,
                             capsLockOff: () -> Void = KeyRemapper.turnCapsLockOff,
                             keyboards: () -> [HIDKeyboardMapping] = KeyRemapper.readKeyboardMappings,
                             pushToKeyboard: (UInt64, [HIDKeyMapping]) -> Bool = KeyRemapper.writeKeyboardMapping,
                             pending: PendingOwnMappings = .shared) {
        update(wantsRemap(key, enabled: enabled) ? .install : .remove,
               read: read, write: write, defaults: defaults, capsLockOff: capsLockOff,
               keyboards: keyboards, pushToKeyboard: pushToKeyboard, pending: pending)
    }

    static func restoreCapsLock() {
        update(.remove)
    }

    @discardableResult
    static func reassertSuperKey(_ key: SuperKey, enabled: Bool,
                                read: () -> Any? = KeyRemapper.readUserKeyMapping,
                                write: ([HIDKeyMapping]) -> Bool = KeyRemapper.writeUserKeyMapping,
                                defaults: UserDefaults = .standard,
                                capsLockOff: () -> Void = KeyRemapper.turnCapsLockOff,
                                keyboards: () -> [HIDKeyboardMapping] = KeyRemapper.readKeyboardMappings,
                                pushToKeyboard: (UInt64, [HIDKeyMapping]) -> Bool = KeyRemapper.writeKeyboardMapping,
                                pending: PendingOwnMappings = .shared) -> Bool {
        if !pending.isEmpty {
            putBackOwnMappings([], present: keyboards(), push: pushToKeyboard, pending: pending)
        }
        guard wantsRemap(key, enabled: enabled) else { return false }
        let raw = read()
        guard let current = KeyMappingMerge.parse(raw) else {
            hyprLog(.error, .lifecycle, "UserKeyMapping check: the list has an entry OsXLand can't read, so it was left unchanged")
            return false
        }
        guard !current.contains(KeyMappingMerge.ours) else {
            return copyListToKeyboardsWithoutOne(current, keyboards: keyboards(), push: pushToKeyboard)
        }
        hyprLog(.notice, .lifecycle, "Caps Lock → F18 mapping is gone (another OsXLand quit, or the list was reset) — putting it back")
        update(.install, read: { raw }, write: write, defaults: defaults, capsLockOff: capsLockOff,
               keyboards: keyboards, pushToKeyboard: pushToKeyboard, pending: pending)
        return true
    }

    private static func copyListToKeyboardsWithoutOne(_ list: [HIDKeyMapping],
                                                     keyboards: [HIDKeyboardMapping],
                                                     push: (UInt64, [HIDKeyMapping]) -> Bool) -> Bool {
        var wrote = false
        for keyboard in keyboards where !keyboard.hasList {
            if push(keyboard.id, list) {
                hyprLog(.notice, .lifecycle,
                        "keyboard \(keyboard.name) (\(hex(keyboard.id))) had no UserKeyMapping, so Caps Lock "
                        + "on it was still Caps Lock — gave it the list (\(list.count) entries)")
                wrote = true
            } else {
                hyprLog(.error, .lifecycle,
                        "keyboard \(keyboard.name) (\(hex(keyboard.id))) has no UserKeyMapping and "
                        + "didn't take the list; Caps Lock on it is still Caps Lock")
            }
        }
        return wrote
    }

    private static func ownMappings(_ keyboards: [HIDKeyboardMapping],
                                    list: [HIDKeyMapping]) -> [HIDKeyboardMapping] {
        keyboards.filter { $0.hasList && $0.list != list }
    }

    private static func putBackOwnMappings(_ keyboards: [HIDKeyboardMapping],
                                           present: [HIDKeyboardMapping],
                                           push: (UInt64, [HIDKeyMapping]) -> Bool,
                                           pending: PendingOwnMappings) {
        for keyboard in keyboards {
            if let own = keyboard.list {
                pending.keep(keyboard.id, name: keyboard.name, list: own)
            } else {
                hyprLog(.error, .lifecycle,
                        "keyboard \(keyboard.name) (\(hex(keyboard.id))) had its own UserKeyMapping that "
                        + "OsXLand can't read; the write replaced it with the list")
            }
        }
        let presentIDs = Set(present.map(\.id))
        for (id, owed) in pending.mappings.sorted(by: { $0.key < $1.key }) {
            guard presentIDs.contains(id) else {
                pending.forget(id)
                hyprLog(.notice, .lifecycle,
                        "keyboard \(owed.name) (\(hex(id))) is gone; its own UserKeyMapping went with it")
                continue
            }
            if push(id, owed.list) {
                pending.forget(id)
                hyprLog(.notice, .lifecycle,
                        "kept keyboard \(owed.name)'s own UserKeyMapping (\(owed.list.count) entries)")
            } else {
                hyprLog(.error, .lifecycle,
                        "keyboard \(owed.name) (\(hex(id))) didn't take its own UserKeyMapping back; "
                        + "it has the list until the next check tries again")
            }
        }
    }

    static func update(_ operation: KeyMappingMerge.Operation,
                       read: () -> Any? = KeyRemapper.readUserKeyMapping,
                       write: ([HIDKeyMapping]) -> Bool = KeyRemapper.writeUserKeyMapping,
                       defaults: UserDefaults = .standard,
                       capsLockOff: () -> Void = KeyRemapper.turnCapsLockOff,
                       keyboards: () -> [HIDKeyboardMapping] = KeyRemapper.readKeyboardMappings,
                       pushToKeyboard: (UInt64, [HIDKeyMapping]) -> Bool = KeyRemapper.writeKeyboardMapping,
                       pending: PendingOwnMappings = .shared) {
        let raw = read()
        let held = loadHeld(from: defaults)
        guard let plan = KeyMappingMerge.plan(operation, read: raw, held: held) else {
            hyprLog(.error, .lifecycle,
                    "UserKeyMapping \(operation.rawValue): the list has an entry OsXLand can't read, "
                    + "so every hidutil mapping was left unchanged")
            return
        }
        if !plan.held.isEmpty {
            saveHeld(plan.held, to: defaults)
        }
        if plan.changed {
            let present = keyboards()
            let own = ownMappings(present, list: KeyMappingMerge.parse(raw) ?? [])
            guard write(plan.mapping) else {
                hyprLog(.error, .lifecycle,
                        "UserKeyMapping \(operation.rawValue): hidutil failed, the mapping is unchanged")
                return
            }
            putBackOwnMappings(own, present: present, push: pushToKeyboard, pending: pending)
            if operation == .install { capsLockOff() }
        }
        saveHeld(plan.held, to: defaults)

        for entry in held where !plan.held.contains(entry) && !plan.restored.contains(entry) {
            hyprLog(.notice, .lifecycle,
                    "dropped the held Caps Lock mapping to \(hex(entry.dst)): the list changed since "
                    + "OsXLand replaced it")
        }
        for entry in plan.displaced {
            hyprLog(.notice, .lifecycle,
                    "Caps Lock had a user mapping to \(hex(entry.dst)). OsXLand's Caps Lock → F18 "
                    + "replaces it while Caps Lock is the SUPER key. It comes back when OsXLand quits "
                    + "or pauses, or the SUPER key changes")
        }
        for entry in plan.restored {
            hyprLog(.notice, .lifecycle, "put back the user's Caps Lock mapping to \(hex(entry.dst))")
        }
        hyprLog(.notice, .lifecycle,
                "UserKeyMapping \(operation.rawValue): \(plan.mapping.count) entries, "
                + (plan.changed ? "written" : "already current"))
    }

    static func readUserKeyMapping() -> Any? {
        let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
        return IOHIDEventSystemClientCopyProperty(client, kIOHIDUserKeyUsageMapKey as CFString)
    }

    static func readKeyboardMappings() -> [HIDKeyboardMapping] {
        withKeyboardServices { services in
            services.map { id, service in
                let name = IOHIDServiceClientCopyProperty(service, kIOHIDProductKey as CFString) as? String
                let list = IOHIDServiceClientCopyProperty(service, kIOHIDUserKeyUsageMapKey as CFString)
                return HIDKeyboardMapping(id: id, name: name ?? "keyboard", hasList: list != nil,
                                          list: list.flatMap(KeyMappingMerge.parse))
            }
        }
    }

    static func writeKeyboardMapping(_ id: UInt64, _ mapping: [HIDKeyMapping]) -> Bool {
        withKeyboardServices { services in
            guard let service = services.first(where: { $0.id == id })?.service else { return false }
            let list = KeyMappingMerge.propertyList(mapping) as CFArray
            guard IOHIDServiceClientSetProperty(service, kIOHIDUserKeyUsageMapKey as CFString, list) else { return false }
            let readBack = IOHIDServiceClientCopyProperty(service, kIOHIDUserKeyUsageMapKey as CFString)
            return KeyMappingMerge.parse(readBack) == mapping
        }
    }

    private static func withKeyboardServices<T>(_ body: ([(id: UInt64, service: IOHIDServiceClient)]) -> T) -> T {
        let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
        return withExtendedLifetime(client) {
            let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] ?? []
            let keyboards = services.compactMap { service -> (id: UInt64, service: IOHIDServiceClient)? in
                guard IOHIDServiceClientConformsTo(service, UInt32(kHIDPage_GenericDesktop),
                                                   UInt32(kHIDUsage_GD_Keyboard)) != 0,
                      let id = IOHIDServiceClientGetRegistryID(service) as? NSNumber else { return nil }
                return (id.uint64Value, service)
            }
            return body(keyboards)
        }
    }

    static func writeUserKeyMapping(_ mapping: [HIDKeyMapping]) -> Bool {
        let json: [String: Any] = [kIOHIDUserKeyUsageMapKey: KeyMappingMerge.propertyList(mapping)]
        guard let data = try? JSONSerialization.data(withJSONObject: json),
              let jsonString = String(data: data, encoding: .utf8) else { return false }

        let task = Process()
        task.launchPath = "/usr/bin/hidutil"
        task.arguments = ["property", "--set", jsonString]
        let errors = Pipe()
        task.standardOutput = FileHandle.nullDevice
        task.standardError = errors
        do {
            try task.run()
        } catch {
            hyprLog(.error, .lifecycle, "could not launch hidutil: \(error.localizedDescription)")
            return false
        }
        let message = errors.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else {
            let text = String(decoding: message, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            hyprLog(.error, .lifecycle, "hidutil exited with status \(task.terminationStatus): \(text)")
            return false
        }
        return true
    }

    static func turnCapsLockOff() {
        changeCapsLock { isOn in
            guard isOn else { return nil }
            hyprLog(.notice, .lifecycle, "Caps Lock was on when the remap went in — turning it off")
            return false
        }
    }

    static func toggleCapsLock() {
        changeCapsLock { !$0 }
    }

    private static func changeCapsLock(_ next: (Bool) -> Bool?) {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }
        var connect: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connect) == KERN_SUCCESS else {
            hyprLog(.notice, .lifecycle, "could not open the HID system to change the Caps Lock state")
            return
        }
        defer { IOServiceClose(connect) }
        var isOn = false
        guard IOHIDGetModifierLockState(connect, Int32(kIOHIDCapsLockState), &isOn) == KERN_SUCCESS,
              let wanted = next(isOn) else { return }
        let result = IOHIDSetModifierLockState(connect, Int32(kIOHIDCapsLockState), wanted)
        if result == KERN_SUCCESS {
            hyprLog(.notice, .lifecycle, "Caps Lock turned \(wanted ? "on" : "off")")
        } else {
            hyprLog(.error, .lifecycle, "Caps Lock could not be turned \(wanted ? "on" : "off") (\(result))")
        }
    }

    static func loadHeld(from defaults: UserDefaults) -> [HIDKeyMapping] {
        guard let data = defaults.data(forKey: heldDefaultsKey) else { return [] }
        return (try? JSONDecoder().decode([HIDKeyMapping].self, from: data)) ?? []
    }

    static func saveHeld(_ held: [HIDKeyMapping], to defaults: UserDefaults) {
        if held.isEmpty {
            defaults.removeObject(forKey: heldDefaultsKey)
        } else if let data = try? JSONEncoder().encode(held) {
            defaults.set(data, forKey: heldDefaultsKey)
        }
    }

    private static func hex(_ usage: UInt64) -> String {
        "0x" + String(usage, radix: 16, uppercase: true)
    }
}

final class KeyboardArrivalWatcher {
    static let checkDelays: [TimeInterval] = [1, 4]

    private let onCheck: (String) -> Void
    private let schedule: (TimeInterval, DispatchWorkItem) -> Void
    private var port: IONotificationPortRef?
    private var iterator: io_iterator_t = 0
    private var pending: [DispatchWorkItem] = []

    init(schedule: @escaping (TimeInterval, DispatchWorkItem) -> Void = { delay, work in
             DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
         },
         onCheck: @escaping (String) -> Void) {
        self.schedule = schedule
        self.onCheck = onCheck
    }

    deinit { stop() }

    func start() {
        guard port == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        IONotificationPortSetDispatchQueue(port, .main)
        let matching = IOServiceMatching("IOHIDEventService") as NSMutableDictionary
        matching[kIOPropertyMatchKey] = [kIOHIDPrimaryUsagePageKey: kHIDPage_GenericDesktop,
                                         kIOHIDPrimaryUsageKey: kHIDUsage_GD_Keyboard]
        let context = Unmanaged.passUnretained(self).toOpaque()
        let result = IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, matching,
                                                      keyboardArrivalCallback, context, &iterator)
        guard result == KERN_SUCCESS else {
            IONotificationPortDestroy(port)
            hyprLog(.error, .lifecycle, "could not watch for keyboards arriving (\(result))")
            return
        }
        self.port = port
        Self.drain(iterator)
        onCheck("keyboard watch started")
        scheduleChecks(reason: "keyboard watch started")
    }

    func stop() {
        pending.forEach { $0.cancel() }
        pending = []
        if iterator != 0 {
            IOObjectRelease(iterator)
            iterator = 0
        }
        if let port {
            IONotificationPortDestroy(port)
            self.port = nil
        }
    }

    fileprivate func keyboardsArrived(_ iterator: io_iterator_t) {
        let count = Self.drain(iterator)
        guard count > 0 else { return }
        hyprLog(.debug, .lifecycle, "\(count) keyboard service(s) arrived")
        noteArrivals()
    }

    func noteArrivals() {
        scheduleChecks(reason: "keyboard arrived")
    }

    private func scheduleChecks(reason: String) {
        pending.forEach { $0.cancel() }
        pending = Self.checkDelays.map { delay in
            let work = DispatchWorkItem { [weak self] in self?.onCheck(reason) }
            schedule(delay, work)
            return work
        }
    }

    @discardableResult
    private static func drain(_ iterator: io_iterator_t) -> Int {
        var count = 0
        while case let service = IOIteratorNext(iterator), service != 0 {
            IOObjectRelease(service)
            count += 1
        }
        return count
    }
}

private func keyboardArrivalCallback(_ context: UnsafeMutableRawPointer?, _ iterator: io_iterator_t) {
    guard let context else { return }
    Unmanaged<KeyboardArrivalWatcher>.fromOpaque(context).takeUnretainedValue().keyboardsArrived(iterator)
}

enum KeyMappingMerge {
    enum Operation: String {
        case install, remove
    }

    struct Plan: Equatable {
        let mapping: [HIDKeyMapping]
        let changed: Bool
        let held: [HIDKeyMapping]
        let displaced: [HIDKeyMapping]
        let restored: [HIDKeyMapping]
    }

    static let capsLock: UInt64 = 0x700000039
    static let f18: UInt64 = 0x70000006D
    static let ours = HIDKeyMapping(src: capsLock, dst: f18)

    static func plan(_ operation: Operation, read raw: Any?, held: [HIDKeyMapping]) -> Plan? {
        guard let current = parse(raw) else { return nil }
        switch operation {
        case .install: return install(current, held: held)
        case .remove: return remove(current, held: held)
        }
    }

    static func parse(_ raw: Any?) -> [HIDKeyMapping]? {
        guard let raw else { return [] }
        guard let items = raw as? [Any] else { return nil }
        var result: [HIDKeyMapping] = []
        for item in items {
            guard let entry = item as? [String: Any], entry.count == 2,
                  let src = usage(entry[kIOHIDKeyboardModifierMappingSrcKey]),
                  let dst = usage(entry[kIOHIDKeyboardModifierMappingDstKey]) else { return nil }
            result.append(HIDKeyMapping(src: src, dst: dst))
        }
        return result
    }

    private static func usage(_ value: Any?) -> UInt64? {
        guard let number = value as? NSNumber,
              number == NSNumber(value: number.uint64Value) else { return nil }
        return number.uint64Value
    }

    static func propertyList(_ mapping: [HIDKeyMapping]) -> [[String: UInt64]] {
        mapping.map {
            [kIOHIDKeyboardModifierMappingSrcKey: $0.src, kIOHIDKeyboardModifierMappingDstKey: $0.dst]
        }
    }

    static func install(_ current: [HIDKeyMapping], held: [HIDKeyMapping]) -> Plan {
        var mapping: [HIDKeyMapping] = []
        var displaced: [HIDKeyMapping] = []
        var hadOurs = false
        var placed = false
        for entry in current {
            if entry == ours {
                hadOurs = true
            } else if entry.src == capsLock {
                displaced.append(entry)
            } else {
                mapping.append(entry)
                continue
            }
            if !placed {
                mapping.append(ours)
                placed = true
            }
        }
        if !placed { mapping.append(ours) }

        let nextHeld = !displaced.isEmpty ? displaced : (hadOurs ? held : [])
        return Plan(mapping: mapping, changed: mapping != current, held: nextHeld,
                    displaced: displaced, restored: [])
    }

    static func remove(_ current: [HIDKeyMapping], held: [HIDKeyMapping]) -> Plan {
        var mapping: [HIDKeyMapping] = []
        var slot: Int?
        for entry in current {
            if entry == ours {
                if slot == nil { slot = mapping.count }
            } else {
                mapping.append(entry)
            }
        }
        guard let slot else {
            return Plan(mapping: current, changed: false, held: [], displaced: [], restored: [])
        }
        var restored: [HIDKeyMapping] = []
        if !mapping.contains(where: { $0.src == capsLock }) {
            restored = held
            mapping.insert(contentsOf: held, at: slot)
        }
        return Plan(mapping: mapping, changed: true, held: [], displaced: [], restored: restored)
    }
}
