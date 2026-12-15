import Cocoa

enum AXCallKind {
    case read, write, action, subscribe
}

enum AXFault: Equatable {
    case none
    case stale
    case busy
    case denied
    case unsupported
    case refused
    case other

    static func classify(_ error: AXError, _ kind: AXCallKind) -> AXFault {
        switch (error, kind) {
        case (.success, _): return .none
        case (.invalidUIElement, _): return .stale
        case (.cannotComplete, _): return .busy
        case (.apiDisabled, _): return .denied
        case (.attributeUnsupported, .read), (.noValue, .read): return .unsupported
        case (.attributeUnsupported, .write): return .refused
        case (.actionUnsupported, .action): return .unsupported
        case (.notificationUnsupported, .subscribe): return .unsupported
        case (.notificationAlreadyRegistered, .subscribe): return .none
        default: return .other
        }
    }
}
