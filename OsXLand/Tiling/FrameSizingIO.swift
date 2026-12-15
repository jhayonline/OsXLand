import Cocoa

struct FrameSizingIO {
    let setMessagingTimeout: (CGWindowID, TimeInterval) -> AXError
    let writeSize: (CGWindowID, CGSize, TimeInterval) -> AXError
    let writePosition: (CGWindowID, CGPoint, TimeInterval) -> AXError
    let readPosition: (CGWindowID, TimeInterval) -> (AXError, CGPoint?)
    let readSize: (CGWindowID, TimeInterval) -> (AXError, CGSize?)
    let now: () -> TimeInterval
    let sleep: (TimeInterval) -> Void
    let currentGeneration: () -> UInt64
    var beginFrameWrite: (CGWindowID, TimeInterval, () -> FrameSizingFailure?) -> AXFrameWriteBatch.BeginResult = {
        windowID, _, _ in .ready(.noop(windowID: windowID))
    }
    var endFrameWrite: (AXFrameWriteBatch.Token, TimeInterval, () -> FrameSizingFailure?) -> AXFrameWriteBatch.EndResult = {
        _, _, _ in .restored
    }
    var traceFrame: ((CGWindowID) -> CGRect?)?
    var serverFrame: ((CGWindowID) -> CGRect?)?
    var suspects = FrameSuspects()
    var suspectKey: (CGWindowID) -> FrameSuspects.Key = { FrameSuspects.Key(pid: 0, windowID: $0) }
}

extension FrameSizingIO {
    static func accessibility(windows: [CGWindowID: HyprWindow],
                              currentGeneration: @escaping () -> UInt64) -> FrameSizingIO {
        var io = FrameSizingIO(
            setMessagingTimeout: { id, timeout in
                windows[id]?.setMessagingTimeout(timeout) ?? .invalidUIElement
            },
            writeSize: { id, size, _ in windows[id]?.writeSize(size) ?? .invalidUIElement },
            writePosition: { id, position, _ in windows[id]?.writePosition(position) ?? .invalidUIElement },
            readPosition: { id, _ in windows[id]?.readPosition() ?? (.invalidUIElement, nil) },
            readSize: { id, _ in windows[id]?.readSize() ?? (.invalidUIElement, nil) },
            now: { ProcessInfo.processInfo.systemUptime },
            sleep: { Thread.sleep(forTimeInterval: $0) },
            currentGeneration: currentGeneration,
            beginFrameWrite: { id, timeout, checkpoint in
                windows[id]?.beginFrameWrite(timeout: timeout, checkpoint: checkpoint)
                    ?? .failed(.invalidUIElement)
            },
            endFrameWrite: { token, timeout, checkpoint in
                AXFrameWriteBatch.accessibility.end(token, timeout: timeout,
                                                    checkpoint: checkpoint)
            }
        )
        io.serverFrame = { WindowStacking.bounds(of: $0) }
        io.suspects = .shared
        io.suspectKey = { FrameSuspects.Key(pid: windows[$0]?.ownerPID ?? 0, windowID: $0) }
        if LogConfig.frameWriteTrace {
            io.traceFrame = { id in
                guard let window = windows[id],
                      case let (.success, origin?) = window.readPosition(),
                      case let (.success, size?) = window.readSize() else { return nil }
                return CGRect(origin: origin, size: size)
            }
        }
        return io
    }
}

final class FrameSuspects {
    struct Key: Hashable {
        let pid: pid_t
        let windowID: CGWindowID
    }

    static let shared = FrameSuspects()

    private var marked: Set<Key> = []

    func mark(_ key: Key) { marked.insert(key) }
    func contains(_ key: Key) -> Bool { marked.contains(key) }
    func forget(windowID: CGWindowID) {
        marked = marked.filter { $0.windowID != windowID }
    }
}
