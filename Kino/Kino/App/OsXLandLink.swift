import AppKit

enum FullScreenStep: Equatable {
    case native, fillTile, restoreTile

    init(isNative: Bool, isTiling: Bool, fillsScreen: Bool, wasFilled: Bool) {
        if isNative || !isTiling { self = .native }
        else if fillsScreen { self = wasFilled ? .restoreTile : .native }
        else { self = .fillTile }
    }

    static func fills(_ frame: CGRect, _ area: CGRect) -> Bool {
        frame.width >= area.width * 0.9 && frame.height >= area.height * 0.9
    }
}

@MainActor
enum OsXLandLink {
    private static let bundleIDs = ["com.jhayonline.OsXLand", "com.jhayonline.OsXLand.debug"]

    static var tool: URL? {
        bundleIDs.lazy
            .flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
            .compactMap { tool(in: $0.bundleURL) }
            .first
    }

    static func tool(in app: URL?) -> URL? {
        guard let tool = app?.appending(path: "Contents/MacOS/osxlandctl"),
              FileManager.default.isExecutableFile(atPath: tool.path) else { return nil }
        return tool
    }

    static func dispatch(_ action: String, with tool: URL) async -> Bool {
        await withCheckedContinuation { done in
            let process = Process()
            process.executableURL = tool
            process.arguments = ["dispatch", action]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { done.resume(returning: $0.terminationStatus == 0) }
            do { try process.run() } catch {
                process.terminationHandler = nil
                done.resume(returning: false)
            }
        }
    }
}
