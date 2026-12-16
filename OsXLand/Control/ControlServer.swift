import Foundation

final class ControlServer {
    typealias Handler = (ControlRequest, @escaping (ControlReply) -> Void) -> Void

    private let path: String
    private let handler: Handler
    private let queue = DispatchQueue(label: "com.jhayonline.OsXLand.control")
    private var listener: Int32 = -1
    private var source: DispatchSourceRead?

    init(path: String = ControlProtocol.socketURL.path, handler: @escaping Handler) {
        self.path = path
        self.handler = handler
    }

    @discardableResult
    func start() -> Bool {
        guard listener < 0 else { return true }
        guard var address = ControlProtocol.socketAddress(path) else {
            hyprLog(.notice, .lifecycle, "control socket: path too long, osxlandctl is off: \(path)")
            return false
        }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            hyprLog(.notice, .lifecycle, "control socket: socket() failed errno=\(errno)")
            return false
        }
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                 withIntermediateDirectories: true)
        unlink(path)
        let previousMask = umask(0o077)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        umask(previousMask)
        guard bound == 0, chmod(path, 0o600) == 0, listen(descriptor, 16) == 0 else {
            hyprLog(.notice, .lifecycle, "control socket: could not listen at \(path) errno=\(errno)")
            close(descriptor)
            return false
        }
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        listener = descriptor
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptPending() }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
        hyprLog(.notice, .lifecycle, "control socket listening at \(path)")
        return true
    }

    func stop() {
        guard listener >= 0 else { return }
        source?.cancel()
        source = nil
        listener = -1
        unlink(path)
    }

    private func acceptPending() {
        while true {
            let client = accept(listener, nil, nil)
            if client < 0 { return }
            _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in self?.serve(client) }
        }
    }

    private func serve(_ client: Int32) {
        ControlProtocol.setTimeouts(client, seconds: 2)
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else {
            hyprLog(.notice, .lifecycle, "control socket: refused a peer of another user")
            close(client)
            return
        }
        guard let data = ControlProtocol.readAll(client),
              let request = ControlProtocol.decode(ControlRequest.self, from: data) else {
            finish(client, .failure("could not read the request"))
            return
        }
        guard request.version == ControlProtocol.version else {
            finish(client, .failure("osxlandctl speaks protocol \(request.version), OsXLand \(ControlProtocol.version): use the osxlandctl inside the running app"))
            return
        }
        DispatchQueue.main.async { [handler] in
            handler(request) { reply in
                DispatchQueue.global(qos: .userInitiated).async { self.finish(client, reply) }
            }
        }
    }

    private func finish(_ client: Int32, _ reply: ControlReply) {
        if let data = ControlProtocol.encode(reply) { _ = ControlProtocol.writeAll(client, data) }
        close(client)
    }
}
