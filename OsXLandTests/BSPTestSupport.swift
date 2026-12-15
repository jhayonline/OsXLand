import Cocoa
@testable import OsXLand

func makeWindow(id: CGWindowID, pid: pid_t = 0) -> HyprWindow {
    let element = AXUIElementCreateApplication(pid)
    return HyprWindow(element: element, windowID: id, ownerPID: pid)
}

func acceptingFrameSizingIOFactory()
    -> ([CGWindowID: HyprWindow], @escaping () -> UInt64) -> FrameSizingIO {
    var positions: [CGWindowID: CGPoint] = [:]
    var sizes: [CGWindowID: CGSize] = [:]
    return { _, generation in
        FrameSizingIO(
            setMessagingTimeout: { _, _ in .success },
            writeSize: { id, size, _ in sizes[id] = size; return .success },
            writePosition: { id, position, _ in positions[id] = position; return .success },
            readPosition: { id, _ in (.success, positions[id] ?? .zero) },
            readSize: { id, _ in (.success, sizes[id] ?? CGSize(width: 100, height: 100)) },
            now: { 0 }, sleep: { _ in }, currentGeneration: generation
        )
    }
}

#if DEBUG
func loggedLines(_ body: () -> Void) -> [String] {
    var lines: [String] = []
    hyprLogTap = { _, _, line in lines.append(line) }
    defer { hyprLogTap = nil }
    body()
    return lines
}
#endif

let defaultRect = CGRect(x: 0, y: 0, width: 1920, height: 1080)
let narrowRect = CGRect(x: 0, y: 0, width: 800, height: 1600)
let defaultGap: CGFloat = 8
let defaultPadding: CGFloat = 8
let defaultMinSlot: CGFloat = 500

class SyntheticScreen: NSScreen {
    private static var nextNumber: UInt32 = 1000
    private let number: UInt32

    override init() {
        number = SyntheticScreen.nextNumber
        SyntheticScreen.nextNumber += 1
        super.init()
    }

    override var localizedName: String { "Synthetic screen \(number)" }
    override var deviceDescription: [NSDeviceDescriptionKey: Any] {
        [NSDeviceDescriptionKey("NSScreenNumber"): NSNumber(value: number)]
    }
    override var backingScaleFactor: CGFloat { 1 }
    override func isEqual(_ object: Any?) -> Bool { self === (object as AnyObject) }
    override var hash: Int { ObjectIdentifier(self).hashValue }
}
