import Foundation

enum Exit {
    static let ok: Int32 = 0
    static let failed: Int32 = 1
    static let usage: Int32 = 2
    static let notRunning: Int32 = 3
}

func fail(_ message: String, _ code: Int32) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

func install(_ args: [String]) -> Never {
    guard args.count <= 1, args.allSatisfy({ $0 == "--system" }) else {
        fail("usage: osxlandctl install [--system]", Exit.usage)
    }
    let me = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    let source = Bundle.main.executableURL?.resolvingSymlinksInPath() ?? me
    guard source.path.contains(".app/Contents/MacOS/") else {
        fail("run install from the osxlandctl inside OsXLand.app, not \(source.path)", Exit.failed)
    }
    let directory = args.isEmpty
        ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin")
        : URL(fileURLWithPath: "/usr/local/bin")
    let link = directory.appendingPathComponent("osxlandctl")
    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil
            || FileManager.default.fileExists(atPath: link.path) {
            try FileManager.default.removeItem(at: link)
        }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
    } catch {
        fail("could not link \(link.path): \(error.localizedDescription)"
             + (args.isEmpty ? "" : " (try: sudo osxlandctl install --system)"), Exit.failed)
    }
    print("linked \(link.path) -> \(source.path)")
    let path = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").map(String.init) ?? []
    if !path.contains(directory.path) {
        print("\(directory.path) is not on your PATH; add it to your shell profile")
    }
    exit(Exit.ok)
}

func send(_ request: ControlRequest) -> ControlReply {
    let path = ControlProtocol.socketURL.path
    guard var address = ControlProtocol.socketAddress(path) else {
        fail("socket path too long: \(path)", Exit.failed)
    }
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { fail("socket() failed: \(String(cString: strerror(errno)))", Exit.failed) }
    let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard connected == 0 else {
        fail("OsXLand is not running (no socket at \(path))", Exit.notRunning)
    }
    ControlProtocol.setTimeouts(descriptor, seconds: 75)
    guard let data = ControlProtocol.encode(request), ControlProtocol.writeAll(descriptor, data) else {
        fail("could not send the request", Exit.failed)
    }
    shutdown(descriptor, SHUT_WR)
    guard let answer = ControlProtocol.readAll(descriptor),
          let reply = ControlProtocol.decode(ControlReply.self, from: answer) else {
        fail("no reply from OsXLand", Exit.failed)
    }
    close(descriptor)
    return reply
}

var args = Array(CommandLine.arguments.dropFirst())
var json = false
while let flag = args.first, flag == "-j" || flag == "--json" {
    json = true
    args.removeFirst()
}
if let flag = args.first, flag.hasPrefix("-"), flag != "-h", flag != "--help" {
    fail("unknown option \(flag)\n\n" + ControlProtocol.usage, Exit.usage)
}

switch args.first {
case nil, "help", "-h", "--help":
    print(ControlProtocol.usage)
    exit(Exit.ok)
case "install":
    install(Array(args.dropFirst()))
default:
    if args.count > 2, args[0].lowercased() == "tray", args[1].lowercased() == "add" {
        let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        args = Array(args.prefix(2)) + args.dropFirst(2).map {
            URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, relativeTo: here).standardizedFileURL.path
        }
    }
    let reply = send(ControlRequest(args: args, json: json))
    if reply.ok {
        if !reply.output.isEmpty { print(reply.output) }
        exit(Exit.ok)
    }
    fail(reply.output, Exit.failed)
}
