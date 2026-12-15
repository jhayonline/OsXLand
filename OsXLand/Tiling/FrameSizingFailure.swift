import Cocoa

enum FrameSizingFailure: Equatable {
    indirect case cleanupFailed(CGWindowID, primary: FrameSizingFailure?, error: AXError)
    case writeFailed(CGWindowID, AXError)
    case readFailed(CGWindowID, AXError)
    case deadlineExceeded
    case attemptsExhausted
    case noFittingSlot(CGWindowID)
    case geometryMismatch(CGWindowID)
    case outsideUsableFrame(CGWindowID)
    case overlap(CGWindowID, CGWindowID)
    case gapViolation(CGWindowID, CGWindowID)
    case windowUnavailable(CGWindowID)
    case duplicateWindowID(CGWindowID)
    case invalidFrame(CGWindowID)
    case superseded
}

extension FrameSizingFailure {
    var isGeometricRefusal: Bool {
        switch self {
        case .geometryMismatch, .outsideUsableFrame, .overlap, .gapViolation: return true
        default: return false
        }
    }

    var isTimeout: Bool {
        switch self {
        case .deadlineExceeded, .attemptsExhausted:
            return true
        case let .writeFailed(_, error):
            return AXFault.classify(error, .write) == .busy
        case let .readFailed(_, error):
            return AXFault.classify(error, .read) == .busy
        case let .cleanupFailed(_, primary, error):
            return primary?.isTimeout ?? (AXFault.classify(error, .write) == .busy)
        default:
            return false
        }
    }

    var isAXFailure: Bool {
        switch self {
        case .writeFailed, .readFailed, .cleanupFailed: return true
        default: return isTimeout
        }
    }

    var isDirectCannotComplete: Bool {
        switch self {
        case let .writeFailed(_, error): AXFault.classify(error, .write) == .busy
        case let .readFailed(_, error): AXFault.classify(error, .read) == .busy
        default: false
        }
    }

    var namedWindowIDs: Set<CGWindowID> {
        switch self {
        case let .cleanupFailed(id, primary, _):
            return primary?.namedWindowIDs ?? [id]
        case let .writeFailed(id, _), let .readFailed(id, _),
             let .noFittingSlot(id), let .geometryMismatch(id), let .outsideUsableFrame(id),
             let .windowUnavailable(id), let .duplicateWindowID(id), let .invalidFrame(id):
            return [id]
        case let .overlap(first, second), let .gapViolation(first, second):
            return [first, second]
        case .deadlineExceeded, .attemptsExhausted, .superseded:
            return []
        }
    }

    var refusingWindowIDs: [CGWindowID] {
        switch self {
        case let .cleanupFailed(_, primary, _):
            return primary?.refusingWindowIDs ?? []
        case let .writeFailed(id, error):
            return isTimeout || AXFault.classify(error, .write) == .stale ? [] : [id]
        case let .geometryMismatch(id), let .outsideUsableFrame(id), let .noFittingSlot(id):
            return [id]
        case let .overlap(first, second), let .gapViolation(first, second):
            return [first, second]
        case .readFailed, .windowUnavailable, .duplicateWindowID, .invalidFrame,
             .deadlineExceeded, .attemptsExhausted, .superseded:
            return []
        }
    }

    var trace: String {
        switch self {
        case let .writeFailed(id, error): return "writeFailed(\(id), \(error.rawValue))"
        case let .readFailed(id, error): return "readFailed(\(id), \(error.rawValue))"
        case let .cleanupFailed(id, primary, error):
            return "cleanupFailed(\(id), primary: \(primary?.trace ?? "nil"), \(error.rawValue))"
        default: return "\(self)"
        }
    }
}
