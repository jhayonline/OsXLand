// Notices new screenshots. macOS saves each one to the folder set in the
// Screenshot app (⌘⇧5 → Options), and marks the file with the extended
// attribute `com.apple.metadata:kMDItemIsScreenCapture`. The watcher listens
// to that folder and hands over every new file that carries the mark, so a
// file merely copied or downloaded there never shows. It needs no Spotlight
// and no permission: HyprOsX is not sandboxed.
//
// Threading: main-thread only.

import AppKit
import ImageIO

/// Where screenshots go.
enum ScreenshotLocation {
    /// `configured` is the `location` value in the `com.apple.screencapture`
    /// defaults, which may start with `~`. Without one, macOS uses the Desktop.
    static func resolve(configured: String?, home: URL) -> URL {
        guard let raw = configured?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return home.appendingPathComponent("Desktop", isDirectory: true)
        }
        if raw == "~" { return home }
        if raw.hasPrefix("~/") {
            return home.appendingPathComponent(String(raw.dropFirst(2)), isDirectory: true)
        }
        return URL(fileURLWithPath: raw, isDirectory: true)
    }

    static func current() -> URL {
        let configured = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location")
        return resolve(configured: configured, home: FileManager.default.homeDirectoryForCurrentUser)
    }
}

/// Picks the new screenshots out of a folder listing. Pure, for tests.
enum ScreenshotScan {
    struct Entry: Equatable {
        var name: String
        var created: Date
        /// carries the screen capture mark
        var isCapture: Bool
    }

    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tif", "tiff", "gif", "bmp"]
    /// A capture older than this is an old file renamed or moved in, not a new one.
    static let maxAge: TimeInterval = 30

    /// The entries that are new screenshots, oldest first: not hidden (macOS
    /// writes a hidden file first and renames it when done), an image, marked
    /// as a capture, not seen before, and made since `since` and lately.
    static func newCaptures(in entries: [Entry], known: Set<String>, since: Date, now: Date) -> [Entry] {
        let earliest = max(since, now.addingTimeInterval(-maxAge))
        return entries
            .filter { entry in
                !entry.name.hasPrefix(".")
                    && imageExtensions.contains((entry.name as NSString).pathExtension.lowercased())
                    && entry.isCapture
                    && !known.contains(entry.name)
                    && entry.created >= earliest
            }
            .sorted { $0.created < $1.created }
    }
}

final class ScreenshotWatcher {
    /// A new screenshot is in place, ready to read.
    var onCapture: (URL) -> Void = { _ in }

    private static let captureMark = "com.apple.metadata:kMDItemIsScreenCapture"
    /// how often to check whether the save folder moved
    private static let locationCheck: TimeInterval = 5
    private static let scanDelay: TimeInterval = 0.12

    private var folder: URL?
    private var source: DispatchSourceFileSystemObject?
    private var locationTimer: Timer?
    private var known: Set<String> = []
    private var since = Date()
    private var scanPending = false
    private(set) var isRunning = false

    func start() {
        mainThreadOnly()
        guard !isRunning else { return }
        isRunning = true
        watch(ScreenshotLocation.current())
        locationTimer = Timer.scheduledTimer(withTimeInterval: Self.locationCheck, repeats: true) { [weak self] _ in
            guard let self else { return }
            let location = ScreenshotLocation.current()
            if location.standardizedFileURL != self.folder?.standardizedFileURL {
                self.watch(location)
            }
        }
    }

    func stop() {
        mainThreadOnly()
        guard isRunning else { return }
        isRunning = false
        locationTimer?.invalidate()
        locationTimer = nil
        source?.cancel()
        source = nil
        folder = nil
    }

    private func watch(_ location: URL) {
        source?.cancel()
        source = nil
        folder = location
        since = Date().addingTimeInterval(-1)
        known = Set(listing(of: location).map(\.name))
        let descriptor = open(location.path, O_EVTONLY)
        guard descriptor >= 0 else {
            hyprLog(.notice, .notch, "screenshot folder \(location.path) can't be watched (errno \(errno)); checking again in \(Int(Self.locationCheck))s")
            folder = nil
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .rename], queue: .main)
        source.setEventHandler { [weak self] in self?.scheduleScan() }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
        hyprLog(.notice, .notch, "watching \(location.path) for screenshots")
    }

    private func scheduleScan() {
        guard !scanPending else { return }
        scanPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.scanDelay) { [weak self] in
            guard let self else { return }
            self.scanPending = false
            self.scan()
        }
    }

    private func scan() {
        guard isRunning, let folder else { return }
        let entries = listing(of: folder)
        let fresh = ScreenshotScan.newCaptures(in: entries, known: known, since: since, now: Date())
        known = Set(entries.map(\.name))
        for entry in fresh {
            hyprLog(.notice, .notch, "new screenshot: \(entry.name)")
            onCapture(folder.appendingPathComponent(entry.name))
        }
    }

    private func listing(of folder: URL) -> [ScreenshotScan.Entry] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.map { name in
            let path = folder.appendingPathComponent(name).path
            let created = (try? FileManager.default.attributesOfItem(atPath: path)[.creationDate] as? Date) ?? .distantPast
            let marked = getxattr(path, Self.captureMark, nil, 0, 0, 0) >= 0
            return ScreenshotScan.Entry(name: name, created: created, isCapture: marked)
        }
    }
}

/// One screenshot as the notch shows it.
struct NotchCapture: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let thumbnail: NSImage
    let pixelSize: CGSize
    let byteCount: Int64

    static func == (a: NotchCapture, b: NotchCapture) -> Bool { a.id == b.id }

    var format: String { url.pathExtension.uppercased() }

    /// Reads the file's size and a small thumbnail. Safe off the main thread.
    static func load(_ url: URL) -> NotchCapture? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
        let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 480,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        return NotchCapture(url: url,
                            thumbnail: NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height)),
                            pixelSize: CGSize(width: width, height: height),
                            byteCount: bytes)
    }
}

/// What the screenshot's buttons do.
enum NotchCaptureAction: Equatable {
    case copy, open, reveal, delete, close

    /// Carries out the file side of the action. `close` does nothing here.
    static func perform(_ action: NotchCaptureAction, on capture: NotchCapture) {
        switch action {
        case .copy:
            let item = NSPasteboardItem()
            if let data = try? Data(contentsOf: capture.url), let image = NSImage(data: data) {
                // PNG and TIFF for apps that paste an image, the file for Finder
                if let tiff = image.tiffRepresentation {
                    item.setData(tiff, forType: .tiff)
                    if let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                        item.setData(png, forType: .png)
                    }
                }
            }
            item.setString(capture.url.absoluteString, forType: .fileURL)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([item])
        case .open:
            NSWorkspace.shared.open(capture.url)
        case .reveal:
            NSWorkspace.shared.activateFileViewerSelecting([capture.url])
        case .delete:
            NSWorkspace.shared.recycle([capture.url]) { _, error in
                if let error {
                    hyprLog(.notice, .notch, "moving \(capture.url.lastPathComponent) to the Trash failed: \(error.localizedDescription)")
                }
            }
        case .close:
            break
        }
    }
}
