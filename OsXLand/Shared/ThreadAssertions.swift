import Foundation

@inlinable
func mainThreadOnly(_ file: StaticString = #fileID, _ line: UInt = #line) {
    #if DEBUG
    precondition(Thread.isMainThread, "must be called on main thread", file: file, line: line)
    #endif
}
