import ServiceManagement
import os

enum LaunchAtLogin {
    private static let log = Logger(subsystem: "com.jhayonline.OsXLand", category: "xenith")

    static func apply(_ wanted: Bool) -> String? {
        let service = SMAppService.mainApp
        let on = service.status == .enabled || service.status == .requiresApproval
        guard wanted != on else {
            return wanted && service.status == .requiresApproval
                ? "Allow OsXLand in System Settings → General → Login Items to launch at login" : nil
        }
        do {
            if wanted { try service.register() } else { try service.unregister() }
            log.notice("launch at login \(wanted ? "on" : "off", privacy: .public)")
        } catch {
            return "launch_at_login: \(error.localizedDescription)"
        }
        return wanted && service.status == .requiresApproval
            ? "Allow OsXLand in System Settings → General → Login Items to launch at login" : nil
    }
}
