import Cocoa

struct WindowSubscriptionLedger {
    static let maxFailedAdds = 5

    private(set) var subscribed: Set<CGWindowID> = []
    private var presentLastPass: Set<CGWindowID> = []
    private var failedAdds: [CGWindowID: Int] = [:]

    func needsAdd(_ id: CGWindowID) -> Bool {
        !subscribed.contains(id) || !presentLastPass.contains(id)
    }

    @discardableResult
    mutating func noteAdd(_ id: CGWindowID, tookHold: Bool) -> Bool {
        if tookHold {
            subscribed.insert(id)
            failedAdds[id] = nil
            return false
        }
        let failures = (failedAdds[id] ?? 0) + 1
        if failures >= Self.maxFailedAdds {
            failedAdds[id] = nil
            subscribed.insert(id)
            return true
        }
        failedAdds[id] = failures
        subscribed.remove(id)
        return false
    }

    mutating func finishPass(present: Set<CGWindowID>) {
        presentLastPass = present
        failedAdds = failedAdds.filter { present.contains($0.key) }
    }

    mutating func noteDestroyEvent() {
        presentLastPass.removeAll()
    }
}

struct AppSubscriptionRetry {
    static let maxAttempts = 5
    static let silentPause: TimeInterval = 1.0

    struct Result: Equatable {
        let name: String
        let error: AXError
        let lastTry: Bool
        let wasOwed: Bool
    }

    private(set) var attempts: [String: Int] = [:]
    private(set) var silentAt: TimeInterval?

    mutating func pass(_ names: [String], now: TimeInterval, add: (String) -> AXError) -> [Result] {
        var results: [Result] = []
        silentAt = nil
        for (index, name) in names.enumerated() {
            let wasOwed = attempts[name] != nil
            let error = add(name)
            let lastTry = note(name, tookHold: AXNotificationService.registered(error))
            results.append(Result(name: name, error: error, lastTry: lastTry, wasOwed: wasOwed))
            guard AXFault.classify(error, .subscribe) == .busy else { continue }
            silentAt = now
            for rest in names[(index + 1)...] where attempts[rest] == nil { attempts[rest] = 0 }
            break
        }
        return results
    }

    func mayAsk(now: TimeInterval) -> Bool {
        silentAt.map { now - $0 >= Self.silentPause } ?? true
    }

    @discardableResult
    mutating func note(_ name: String, tookHold: Bool) -> Bool {
        guard !tookHold else {
            attempts[name] = nil
            return false
        }
        let tries = (attempts[name] ?? 0) + 1
        attempts[name] = tries
        return tries == Self.maxAttempts
    }

    var due: [String] { Self.inAddOrder(attempts.filter { $0.value < Self.maxAttempts }.keys) }

    var gaveUp: [String] { Self.inAddOrder(attempts.filter { $0.value >= Self.maxAttempts }.keys) }

    static func inAddOrder(_ names: some Sequence<String>) -> [String] {
        let order = AXNotificationService.appNotifications
        func rank(_ name: String) -> Int { order.firstIndex(of: name) ?? order.count }
        return names.sorted { (rank($0), $0) < (rank($1), $1) }
    }
}

final class AXNotificationService {
    static func activateInitialSubscriptions<Window>(
        initialWindows: [Window],
        attach: () -> Void,
        subscribe: ([Window]) -> Void
    ) {
        attach()
        subscribe(initialWindows)
    }

    static func subscriptionRecorded(destroyed error: AXError) -> Bool {
        registered(error)
    }

    static func registered(_ error: AXError) -> Bool {
        AXFault.classify(error, .subscribe) == .none
    }

    static func windowSubscriptionsRecorded(destroyed: AXError, miniaturized: AXError,
                                            deminiaturized: AXError) -> Bool {
        registered(destroyed) && registered(miniaturized) && registered(deminiaturized)
    }

    static let appNotifications: [String] = [
        kAXWindowCreatedNotification as String,
        kAXFocusedWindowChangedNotification as String,
        kAXMainWindowChangedNotification as String,
        kAXWindowMovedNotification as String,
        kAXWindowResizedNotification as String,
    ]

    enum Kind {
        case windowCreated
        case windowDestroyed
        case windowMiniaturized
        case windowDeminiaturized
        case focusedWindowChanged
        case mainWindowChanged
    }

    var onEvent: ((Kind, pid_t) -> Void)?

    var onWindowCreated: ((pid_t, CreatedWindow) -> Void)?

    var onFrameChange: ((CGWindowID) -> Void)?

    static func isFrameChange(_ notification: String) -> Bool {
        notification == kAXWindowMovedNotification as String
            || notification == kAXWindowResizedNotification as String
    }

    func routeFrameChange(notification: String, windowID: CGWindowID) {
        guard Self.isFrameChange(notification), windowID != 0 else { return }
        onFrameChange?(windowID)
    }

    private final class Entry {
        let observer: AXObserver
        let appElement: AXUIElement
        var ledger = WindowSubscriptionLedger()
        var appRetry = AppSubscriptionRetry()
        var windowElements: [CGWindowID: AXUIElement] = [:]

        init(observer: AXObserver, appElement: AXUIElement) {
            self.observer = observer
            self.appElement = appElement
        }
    }

    private var entries: [pid_t: Entry] = [:]
    private var retrying: [pid_t: Int] = [:]

    deinit {
        for entry in entries.values {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(entry.observer), .commonModes)
        }
    }

    private let selfPID = ProcessInfo.processInfo.processIdentifier

    func attachToRunningApps() {
        mainThreadOnly()
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            attach(pid: app.processIdentifier)
        }
    }

    func attach(pid: pid_t) {
        mainThreadOnly()
        guard pid != selfPID else { return }
        guard entries[pid] == nil, retrying[pid] == nil else { return }
        attemptAttach(pid: pid)
    }

    func detach(pid: pid_t) {
        mainThreadOnly()
        retrying[pid] = nil
        guard let entry = entries.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(entry.observer), .commonModes)
        hyprLog(.debug, .discovery, "AX observer detached pid=\(pid)")
    }

    func detachAll() {
        mainThreadOnly()
        for pid in Array(entries.keys) { detach(pid: pid) }
        retrying.removeAll()
    }

    func ensureWindowSubscriptions(for snapshot: [HyprWindow]) {
        mainThreadOnly()
        retryAttaches()
        retryAppSubscriptions()
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for window in snapshot where entries[window.ownerPID] == nil {
            attach(pid: window.ownerPID)
        }
        for window in snapshot {
            guard let entry = entries[window.ownerPID] else { continue }
            let wid = window.windowID
            guard entry.ledger.needsAdd(wid) else { continue }

            let element = window.element
            let destroyedErr = AXObserverAddNotification(entry.observer, element, kAXUIElementDestroyedNotification as CFString, refcon)
            let miniErr = AXObserverAddNotification(entry.observer, element, kAXWindowMiniaturizedNotification as CFString, refcon)
            let deminiErr = AXObserverAddNotification(entry.observer, element, kAXWindowDeminiaturizedNotification as CFString, refcon)

            if destroyedErr != .notificationAlreadyRegistered || entry.windowElements[wid] == nil {
                entry.windowElements[wid] = element
            }
            let tookHold = Self.windowSubscriptionsRecorded(destroyed: destroyedErr, miniaturized: miniErr,
                                                            deminiaturized: deminiErr)
            let errors = "destroy err \(destroyedErr.rawValue), miniaturized err \(miniErr.rawValue),"
                + " deminiaturized err \(deminiErr.rawValue)"
            if entry.ledger.noteAdd(wid, tookHold: tookHold) {
                hyprLog(.notice, .discovery, "window \(wid) AX subscriptions incomplete after"
                        + " \(WindowSubscriptionLedger.maxFailedAdds) tries (\(errors)) — its close or"
                        + " minimize may wait for the reconcile poll")
            } else {
                hyprLog(.debug, .discovery, tookHold
                    ? "window subscriptions for window \(wid): \(errors)"
                    : "window subscriptions failed for window \(wid) (\(errors)) — retrying next poll")
            }
        }
        let presentByPID = Dictionary(grouping: snapshot, by: \.ownerPID)
        for (pid, entry) in entries {
            entry.ledger.finishPass(present: Set((presentByPID[pid] ?? []).map(\.windowID)))
        }
    }

    private func attemptAttach(pid: pid_t) {
        var observer: AXObserver?
        let createErr = AXObserverCreate(pid, axNotificationCallback, &observer)
        guard createErr == .success, let observer else {
            handleAttachFailure(pid: pid, err: createErr)
            return
        }

        let entry = Entry(observer: observer, appElement: AXUIElementCreateApplication(pid))
        AXUIElementSetMessagingTimeout(entry.appElement, AccessibilityManager.discoveryMessagingTimeout)
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        entries[pid] = entry
        retrying[pid] = nil
        addAppSubscriptions(Self.appNotifications, pid: pid, entry: entry)
        hyprLog(.debug, .discovery, "AX observer attached pid=\(pid)"
                + (entry.appRetry.due.isEmpty ? "" : ", still owed \(entry.appRetry.due)"))
        guard !entry.appRetry.due.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self, let entry = self.entries[pid], !entry.appRetry.due.isEmpty else { return }
            self.addAppSubscriptions(entry.appRetry.due, pid: pid, entry: entry)
        }
    }

    private func addAppSubscriptions(_ names: [String], pid: pid_t, entry: Entry) {
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let results = entry.appRetry.pass(names, now: CFAbsoluteTimeGetCurrent()) { name in
            AXObserverAddNotification(entry.observer, entry.appElement, name as CFString, refcon)
        }
        for result in results {
            let (name, err, wasOwed) = (result.name, result.error, result.wasOwed)
            let tookHold = Self.registered(err)
            if result.lastTry {
                let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "pid \(pid)"
                let effect = name == kAXWindowCreatedNotification as String
                    ? "its new windows wait for a focus event or the reconcile poll"
                    : name == kAXFocusedWindowChangedNotification as String
                        ? "its focus changes wait for the next poll"
                        : Self.isFrameChange(name)
                            ? "the chrome follows its windows' moves only at the next refresh"
                            : "floater stacking may lag"
                hyprLog(.notice, .discovery, "AX observer for \(bundle) pid=\(pid) has no \(name) subscription"
                        + " after \(AppSubscriptionRetry.maxAttempts) tries (err \(err.rawValue)) — \(effect)")
            } else if tookHold && wasOwed {
                hyprLog(.debug, .discovery, "AX observer pid=\(pid): \(name) subscription took on retry")
            }
        }
    }

    private func retryAppSubscriptions() {
        let now = CFAbsoluteTimeGetCurrent()
        for (pid, entry) in entries where !entry.appRetry.due.isEmpty && entry.appRetry.mayAsk(now: now) {
            addAppSubscriptions(entry.appRetry.due, pid: pid, entry: entry)
        }
    }

    private func retryAttaches() {
        for pid in retrying.keys.sorted() where entries[pid] == nil {
            attemptAttach(pid: pid)
        }
    }

    private func handleAttachFailure(pid: pid_t, err: AXError) {
        let tries = (retrying[pid] ?? 0) + 1
        guard tries < AppSubscriptionRetry.maxAttempts else {
            retrying[pid] = nil
            hyprLog(.notice, .discovery, "AX observer attach gave up for pid=\(pid) after \(tries) tries"
                    + " (create err \(err.rawValue)) — reconcile poll covers it")
            return
        }
        retrying[pid] = tries
        hyprLog(.debug, .discovery, "AX observer attach failed pid=\(pid) (create err \(err.rawValue))"
                + (tries == 1 ? " — retrying in 2s, then on later polls" : " — retrying on a later poll"))
        guard tries == 1 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self else { return }
            guard self.retrying[pid] != nil, self.entries[pid] == nil else { return }
            self.attemptAttach(pid: pid)
        }
    }

    fileprivate func handle(notification: String, element: AXUIElement, observer: AXObserver) {
        if Self.isFrameChange(notification) {
            var wid: CGWindowID = 0
            guard _AXUIElementGetWindow(element, &wid) == .success else { return }
            routeFrameChange(notification: notification, windowID: wid)
            return
        }
        var pid: pid_t = 0
        let elementPID = AXUIElementGetPid(element, &pid) == .success ? pid : nil
        let observerPID = entries.first { CFEqual($0.value.observer, observer) }?.key
        var created: CreatedWindow?
        if notification == kAXWindowCreatedNotification as String {
            var wid: CGWindowID = 0
            let read = _AXUIElementGetWindow(element, &wid) == .success && wid != 0
            created = CreatedWindow(windowID: read ? wid : nil, element: element)
        }
        route(notification: notification, elementPID: elementPID, observerPID: observerPID, created: created)
    }

    func route(notification: String, elementPID: pid_t?, observerPID: pid_t?,
               created: CreatedWindow? = nil) {
        let kind: Kind
        switch notification {
        case kAXWindowCreatedNotification as String:        kind = .windowCreated
        case kAXUIElementDestroyedNotification as String:   kind = .windowDestroyed
        case kAXWindowMiniaturizedNotification as String:   kind = .windowMiniaturized
        case kAXWindowDeminiaturizedNotification as String: kind = .windowDeminiaturized
        case kAXFocusedWindowChangedNotification as String: kind = .focusedWindowChanged
        case kAXMainWindowChangedNotification as String:    kind = .mainWindowChanged
        default: return
        }
        guard let pid = elementPID ?? observerPID else { return }
        if kind == .windowDestroyed { entries[pid]?.ledger.noteDestroyEvent() }
        onEvent?(kind, pid)
        if kind == .windowCreated {
            onWindowCreated?(pid, created ?? CreatedWindow(windowID: nil, element: nil))
        }
    }
}

private func axNotificationCallback(
    _ observer: AXObserver,
    _ element: AXUIElement,
    _ notification: CFString,
    _ refcon: UnsafeMutableRawPointer?
) {
    guard let refcon else { return }
    let service = Unmanaged<AXNotificationService>.fromOpaque(refcon).takeUnretainedValue()
    service.handle(notification: notification as String, element: element, observer: observer)
}
