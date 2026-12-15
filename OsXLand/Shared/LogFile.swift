import Foundation
import os

final class DebugLogFile {
    static let shared = DebugLogFile()

    static let defaultMaxBytes: UInt64 = 20 * 1024 * 1024

    let fileURL: URL

    let isAvailable: Bool

    private let maxBytes: UInt64
    private let queue = DispatchQueue(label: "com.jhayonline.OsXLand.debuglogfile")
    private let stamp: DateFormatter

    private var handle: FileHandle?
    private var bytesWritten: UInt64 = 0

    convenience init() {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.jhayonline.OsXLand"
        let directory = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Logs/OsXLand", isDirectory: true)
        self.init(directory: directory, fileName: "\(bundleID).log")
    }

    init(directory: URL, fileName: String, maxBytes: UInt64 = DebugLogFile.defaultMaxBytes) {
        self.fileURL = directory.appendingPathComponent(fileName, isDirectory: false)
        self.maxBytes = maxBytes

        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSZ"
        self.stamp = stamp

        let fm = FileManager.default
        var opened: FileHandle?
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            if !fm.fileExists(atPath: fileURL.path) {
                fm.createFile(atPath: fileURL.path, contents: nil)
            }
            opened = try FileHandle(forWritingTo: fileURL)
        } catch {
            opened = nil
        }
        handle = opened
        isAvailable = opened != nil
        bytesWritten = ((try? opened?.seekToEnd()) ?? nil) ?? 0

        if !isAvailable {
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.jhayonline.OsXLand",
                   category: LogCategory.lifecycle.rawValue)
                .notice("file log unavailable at \(self.fileURL.path, privacy: .public)")
        }
    }

    func append(level: LogLevel, category: LogCategory, message: String, date: Date = Date()) {
        guard isAvailable else { return }
        queue.async { [self] in
            write("\(stamp.string(from: date)) [\(level.label)] [\(category.rawValue)] \(message)\n")
        }
    }

    func flush() {
        guard isAvailable else { return }
        queue.sync { try? handle?.synchronize() }
    }

    private func write(_ line: String) {
        guard let handle, let data = line.data(using: .utf8) else { return }
        do {
            try handle.write(contentsOf: data)
        } catch {
            self.handle = nil
            return
        }
        bytesWritten += UInt64(data.count)
        if bytesWritten > maxBytes { rotate() }
    }

    private func rotate() {
        try? handle?.close()
        handle = nil
        bytesWritten = 0

        let archive = fileURL.appendingPathExtension("1")
        let fm = FileManager.default
        try? fm.removeItem(at: archive)
        do {
            try fm.moveItem(at: fileURL, to: archive)
            fm.createFile(atPath: fileURL.path, contents: nil)
            handle = try FileHandle(forWritingTo: fileURL)
        } catch {
            handle = nil
        }
    }
}
