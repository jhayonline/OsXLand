import Foundation

struct ControlRequest: Codable, Equatable {
    var version = ControlProtocol.version
    let args: [String]
    var json = false
}

struct ControlReply: Codable, Equatable {
    let ok: Bool
    let output: String

    static func success(_ output: String) -> ControlReply { ControlReply(ok: true, output: output) }
    static func failure(_ output: String) -> ControlReply { ControlReply(ok: false, output: output) }
}

enum ControlProtocol {
    static let version = 1
    static let maximumMessageBytes = 64 * 1024
    static let socketName = "osxland.sock"

    static let usage = """
    usage: osxlandctl [-j] <command> [args]

    commands:
      dispatch <action> [args]   run an action, as a keybind would
      workspaces                 workspaces in use
      clients                    every window OsXLand manages
      activewindow               the focused window
      monitors                   displays and the workspace each shows
      reload                     rebuild and apply the config
      status                     tiling, Accessibility, config, Xenith
      version                    the running OsXLand
      restart                    quit and reopen OsXLand
      update                     check for an update now and install it
      timer [25m|add 5m|cancel]  start, extend or stop the notch timer; no argument shows it
      tray [list|add <files>|clear]  the notch's file tray
      notch preview lock|onboarding  play the lock animation or the welcome tour
      install [--system]         link osxlandctl into ~/.local/bin (/usr/local/bin with --system)

    -j prints JSON (workspaces, clients, activewindow, monitors).

    actions (Hyprland names):
      movefocus l|r|u|d          swapwindow l|r|u|d         movewindow l|r|u|d|mon:l|...
      workspace 1-10|e+1|e-1     movetoworkspace 1-10|empty|special
      movetoworkspacesilent 1-10|special                    togglefloating   togglesplit
      fullscreen                 killactive                 cyclenext [prev]
      togglespecialworkspace [name]                         exec <command>

    Every osxland:// action name works too (switchWorkspace 3, cycleWorkspace -1,
    resizeDirection l, toggleTiling, retileAll, ...), plus launchApp <bundle id>,
    saveLayout, toggleCustomScratchpad <name>, showWindowRules and toggleNotch.
    See docs/osxlandctl.md.
    """

    static var supportDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OsXLand", isDirectory: true)
    }

    static var socketURL: URL { supportDirectory.appendingPathComponent(socketName) }

    static func encode<T: Encodable>(_ value: T) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(value)
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        try? JSONDecoder().decode(type, from: data)
    }

    static func socketAddress(_ path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard !bytes.isEmpty, bytes.count < capacity else { return nil }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        return address
    }

    static func readAll(_ descriptor: Int32, limit: Int = maximumMessageBytes) -> Data? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            if count == 0 { return data }
            if count < 0 {
                if errno == EINTR { continue }
                return nil
            }
            data.append(buffer, count: count)
            if data.count > limit { return nil }
        }
    }

    static func writeAll(_ descriptor: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return true }
            var offset = 0
            while offset < raw.count {
                let written = write(descriptor, base + offset, raw.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += written
            }
            return true
        }
    }

    static func setTimeouts(_ descriptor: Int32, seconds: Int) {
        var timeout = timeval(tv_sec: seconds, tv_usec: 0)
        let size = socklen_t(MemoryLayout<timeval>.size)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, size)
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, size)
        var one: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }
}
