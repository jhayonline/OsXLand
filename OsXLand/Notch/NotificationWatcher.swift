import AppKit
import SQLite3

struct AppNotification: Equatable {
    let id: Int64
    let bundleID: String
    let title: String
    let subtitle: String
    let body: String
    let delivered: Date?

    static func parse(id: Int64, bundleID: String?, data: Data, delivered: Double?) -> AppNotification? {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        let request = plist["req"] as? [String: Any] ?? [:]
        let app = bundleID ?? plist["app"] as? String ?? ""
        let title = (request["titl"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let subtitle = (request["subt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let body = (request["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !app.isEmpty, !(title.isEmpty && subtitle.isEmpty && body.isEmpty) else { return nil }
        return AppNotification(id: id, bundleID: app, title: title, subtitle: subtitle, body: body,
                               delivered: delivered.map { Date(timeIntervalSinceReferenceDate: $0) })
    }

    static let ignoredBundles: Set<String> = ["com.jhayonline.OsXLand", "com.apple.usernotificationsd"]
    static let maxAge: TimeInterval = 30

    func isFresh(now: Date) -> Bool {
        guard let delivered else { return true }
        return now.timeIntervalSince(delivered) < Self.maxAge
    }
}

final class NotificationWatcher {
    enum Access: Equatable {
        case unknown
        case granted
        case denied
    }

    var onNotification: (AppNotification) -> Void = { _ in }
    var onAccessChange: (Access) -> Void = { _ in }

    static let pollInterval: TimeInterval = 1
    static let retryInterval: TimeInterval = 10

    static var databaseURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Group Containers/group.com.apple.usernoted/db2/db")
    }

    private let queue = DispatchQueue(label: "com.jhayonline.OsXLand.notifications")
    private var timer: DispatchSourceTimer?
    private var db: OpaquePointer?
    private var lastID: Int64?
    private var access = Access.unknown
    private var lastAttempt = Date.distantPast
    private var loggedSchema = false

    func start() {
        mainThreadOnly()
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: Self.pollInterval, leeway: .milliseconds(200))
        t.setEventHandler { [weak self] in self?.poll() }
        timer = t
        t.resume()
        hyprLog(.notice, .notch, "watching notifications")
    }

    func stop() {
        mainThreadOnly()
        timer?.cancel()
        timer = nil
        queue.async { [weak self] in
            guard let self else { return }
            if let db = self.db { sqlite3_close(db) }
            self.db = nil
            self.lastID = nil
            self.access = .unknown
            self.lastAttempt = .distantPast
        }
    }

    private func poll() {
        if db == nil {
            guard Date().timeIntervalSince(lastAttempt) >= Self.retryInterval || access == .unknown else { return }
            lastAttempt = Date()
            guard open() else { return }
        }
        guard let db else { return }
        if lastID == nil {
            lastID = scalar(db, "SELECT IFNULL(MAX(rec_id), 0) FROM record") ?? 0
            hyprLog(.notice, .notch, "notifications start after record \(lastID ?? 0)")
            return
        }
        let (newest, found) = fetch(db, after: lastID ?? 0)
        guard let newest else { return }
        lastID = max(lastID ?? 0, newest)
        let now = Date()
        for item in found where !AppNotification.ignoredBundles.contains(item.bundleID) && item.isFresh(now: now) {
            hyprLog(.notice, .notch, "notification \(item.id) from \(item.bundleID)")
            DispatchQueue.main.async { [weak self] in self?.onNotification(item) }
        }
    }

    private func open() -> Bool {
        var handle: OpaquePointer?
        let path = Self.databaseURL.path
        let result = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        var ok = result == SQLITE_OK
        if ok, let handle {
            ok = sqlite3_exec(handle, "SELECT 1 FROM record LIMIT 1", nil, nil, nil) == SQLITE_OK
            if !ok {
                hyprLog(.notice, .notch, "notification database refused: \(String(cString: sqlite3_errmsg(handle)))")
            }
        }
        if !ok {
            if let handle { sqlite3_close(handle) }
            setAccess(.denied)
            return false
        }
        db = handle
        setAccess(.granted)
        return true
    }

    private func setAccess(_ next: Access) {
        guard next != access else { return }
        access = next
        hyprLog(.notice, .notch, "notification database \(next == .granted ? "readable" : "not readable: OsXLand needs Full Disk Access")")
        DispatchQueue.main.async { [weak self] in self?.onAccessChange(next) }
    }

    private func scalar(_ db: OpaquePointer, _ sql: String) -> Int64? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            logSchema(db)
            return nil
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return sqlite3_column_int64(statement, 0)
    }

    private func fetch(_ db: OpaquePointer, after id: Int64) -> (newest: Int64?, items: [AppNotification]) {
        let sql = """
            SELECT r.rec_id, a.identifier, r.data, r.delivered_date
            FROM record r LEFT JOIN app a ON a.app_id = r.app_id
            WHERE r.rec_id > ? ORDER BY r.rec_id LIMIT 20
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            logSchema(db)
            return (nil, [])
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, id)
        var items: [AppNotification] = []
        var newest: Int64?
        while sqlite3_step(statement) == SQLITE_ROW {
            let rec = sqlite3_column_int64(statement, 0)
            newest = max(newest ?? rec, rec)
            let bundle = sqlite3_column_text(statement, 1).map { String(cString: $0) }
            let bytes = sqlite3_column_blob(statement, 2)
            let count = Int(sqlite3_column_bytes(statement, 2))
            let delivered = sqlite3_column_type(statement, 3) == SQLITE_NULL ? nil : sqlite3_column_double(statement, 3)
            guard let bytes, count > 0 else { continue }
            let data = Data(bytes: bytes, count: count)
            if let item = AppNotification.parse(id: rec, bundleID: bundle, data: data, delivered: delivered) {
                items.append(item)
            } else {
                hyprLog(.notice, .notch, "notification \(rec) from \(bundle ?? "?") could not be read (\(count) bytes)")
            }
        }
        return (newest, items)
    }

    private func logSchema(_ db: OpaquePointer) {
        guard !loggedSchema else { return }
        loggedSchema = true
        hyprLog(.notice, .notch, "notification query failed: \(String(cString: sqlite3_errmsg(db)))")
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT name, sql FROM sqlite_master WHERE type = 'table'", -1, &statement, nil)
            == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            let name = sqlite3_column_text(statement, 0).map { String(cString: $0) } ?? "?"
            let sql = sqlite3_column_text(statement, 1).map { String(cString: $0) } ?? ""
            hyprLog(.notice, .notch, "notification table \(name): \(sql)")
        }
    }
}

enum NotificationBanner {
    static let centerBundle = "com.apple.notificationcenterui"

    static func closeVisible(attempt: Int = 0) {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: centerBundle).first else {
            hyprLog(.notice, .notch, "notification center process not found; banner left")
            return
        }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        var banners: [AXUIElement] = []
        collectBanners(root, depth: 0, into: &banners)
        if banners.isEmpty {
            if attempt < 6 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { closeVisible(attempt: attempt + 1) }
            } else {
                hyprLog(.notice, .notch, "no banner found to close; tree: \(describe(root, depth: 0))")
            }
            return
        }
        for banner in banners {
            let actions = actionNames(banner)
            if let close = actions.first(where: { $0.localizedCaseInsensitiveContains("close") }) {
                let result = AXUIElementPerformAction(banner, close as CFString)
                hyprLog(.notice, .notch, "closed a banner (\(result == .success ? "ok" : "error \(result.rawValue)"))")
            } else {
                hyprLog(.notice, .notch, "banner has no close action; actions: \(actions.map(shortAction))")
            }
        }
    }

    private static func collectBanners(_ element: AXUIElement, depth: Int, into found: inout [AXUIElement]) {
        guard depth < 10 else { return }
        let subrole = string(element, kAXSubroleAttribute) ?? ""
        if subrole.hasPrefix("AXNotificationCenter") && (subrole.contains("Banner") || subrole.contains("Alert")) {
            found.append(element)
            return
        }
        for child in children(element) { collectBanners(child, depth: depth + 1, into: &found) }
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success
        else { return [] }
        return value as? [AXUIElement] ?? []
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func actionNames(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
        return names as? [String] ?? []
    }

    private static func shortAction(_ name: String) -> String {
        name.components(separatedBy: "\n").first ?? name
    }

    private static func describe(_ element: AXUIElement, depth: Int) -> String {
        guard depth < 5 else { return "…" }
        let role = string(element, kAXRoleAttribute) ?? "?"
        let subrole = string(element, kAXSubroleAttribute).map { "/\($0)" } ?? ""
        let kids = children(element).prefix(6).map { describe($0, depth: depth + 1) }
        return kids.isEmpty ? "\(role)\(subrole)" : "\(role)\(subrole)[\(kids.joined(separator: ","))]"
    }
}
