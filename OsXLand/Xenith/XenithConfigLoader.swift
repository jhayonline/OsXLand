import Foundation
import os

struct XenithDiagnostic: Decodable, Equatable {
    var message: String
    var file: String?
    var line: Int?
    var column: Int?
    var help: String?

    var summary: String {
        var place = ""
        if let file { place = (file as NSString).lastPathComponent }
        if let line { place += ":\(line)" }
        if let column { place += ":\(column)" }
        let text = place.isEmpty ? message : "\(place): \(message)"
        return help.map { "\(text) (\($0))" } ?? text
    }
}

struct XenithBuildReport: Equatable {
    var success: Bool
    var executable: String?
    var diagnostics: [XenithDiagnostic]
    var error: String?

    static func parse(_ output: String) -> XenithBuildReport {
        var report = XenithBuildReport(success: false, executable: nil, diagnostics: [], error: nil)
        for line in output.split(whereSeparator: \.isNewline) {
            guard let data = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = object["type"] as? String else { continue }
            switch type {
            case "diagnostic":
                if let d = try? JSONDecoder().decode(XenithDiagnostic.self, from: data) { report.diagnostics.append(d) }
            case "error":
                report.error = object["message"] as? String ?? "xenith failed"
            case "build":
                report.success = object["success"] as? Bool ?? false
                report.executable = object["executable"] as? String
            default:
                break
            }
        }
        return report
    }

    var failureMessage: String {
        if let first = diagnostics.first {
            let more = diagnostics.count > 1 ? " (+\(diagnostics.count - 1) more)" : ""
            return first.summary + more
        }
        return error ?? "xenith build failed"
    }
}

enum XenithConfigOutcome: Equatable {
    case absent
    case xenithMissing
    case failed(String)
    case loaded(XenithSettings, problems: [String])
}

final class XenithConfigLoader {
    static let minimumVersion = [0, 4, 0]
    static let runTimeout: TimeInterval = 5
    static let buildTimeout: TimeInterval = 60
    private static let log = Logger(subsystem: "com.jhayonline.OsXLand", category: "xenith")

    let configDirectory: URL
    let libraryDirectory: URL

    init(configDirectory: URL = XenithConfigLoader.defaultConfigDirectory,
         libraryDirectory: URL = XenithConfigLoader.defaultLibraryDirectory) {
        self.configDirectory = configDirectory
        self.libraryDirectory = libraryDirectory
    }

    static var defaultConfigDirectory: URL {
        let env = ProcessInfo.processInfo.environment
        if let override = env["OSXLAND_CONFIG_DIR"], !override.isEmpty { return URL(fileURLWithPath: override) }
        let base = env["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : $0 }
            ?? (NSHomeDirectory() as NSString).appendingPathComponent(".config")
        return URL(fileURLWithPath: base).appendingPathComponent("osxland")
    }

    static var defaultLibraryDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OsXLand/xenith/osxland")
    }

    var hasConfig: Bool {
        FileManager.default.fileExists(atPath: configDirectory.appendingPathComponent("xenith.toml").path)
    }

    static func xenithExecutable() -> URL? {
        try? ProgramResolver.resolve("xenith")
    }

    func load() -> XenithConfigOutcome {
        guard hasConfig else { return .absent }
        guard let xenith = Self.xenithExecutable() else { return .xenithMissing }
        if let version = Self.run(xenith, ["--version"], in: configDirectory, timeout: 5).flatMap({ Self.version(in: $0.stdout) }),
           version.lexicographicallyPrecedes(Self.minimumVersion) {
            let have = version.map(String.init).joined(separator: ".")
            return .failed("OsXLand needs xenith 0.4.0 or newer and found \(have). Run: brew upgrade xenith")
        }
        installLibrary()
        let build = Self.run(xenith, ["build", "--message-format", "json"], in: configDirectory,
                             timeout: Self.buildTimeout)
        guard let build else { return .failed("xenith build took longer than \(Int(Self.buildTimeout)) s") }
        let report = XenithBuildReport.parse(build.stdout)
        guard report.success, let executable = report.executable else {
            Self.log.notice("xenith build failed: \(report.failureMessage, privacy: .public)")
            return .failed(report.failureMessage)
        }
        let run = Self.run(URL(fileURLWithPath: executable), [], in: configDirectory,
                           timeout: Self.runTimeout, extraEnvironment: ["XENITH_MESSAGE_FORMAT": "json"])
        guard let run else { return .failed("the config ran longer than \(Int(Self.runTimeout)) s") }
        guard run.status == 0 else {
            let runtime = XenithBuildReport.parse(run.stderr)
            let message = runtime.diagnostics.first?.summary ?? run.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failed(message.isEmpty ? "the config exited with \(run.status)" : message)
        }
        do {
            let doc = try XenithConfigDocument.decode(Data(run.stdout.utf8))
            let (settings, problems) = XenithTranslation.settings(from: doc)
            for problem in problems { Self.log.notice("xenith config: \(problem, privacy: .public)") }
            return .loaded(settings, problems: problems)
        } catch {
            return .failed("OsXLand couldn't read the config's output: \(Self.describe(error))")
        }
    }

    static func version(in text: String) -> [Int]? {
        guard let word = text.split(separator: " ").dropFirst().first else { return nil }
        let parts = word.split(separator: ".").compactMap { Int($0) }
        return parts.count == 3 ? parts : nil
    }

    static func describe(_ error: Error) -> String {
        guard let decoding = error as? DecodingError else { return error.localizedDescription }
        switch decoding {
        case .keyNotFound(let key, let context):
            return "missing \((context.codingPath + [key]).map(\.stringValue).joined(separator: "."))"
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context):
            let path = context.codingPath.map(\.stringValue).joined(separator: ".")
            return path.isEmpty ? context.debugDescription : "\(path): \(context.debugDescription)"
        @unknown default:
            return error.localizedDescription
        }
    }

    func installLibrary(from bundled: URL? = Bundle.main.url(forResource: "osxland", withExtension: nil)) {
        guard let bundled else { return }
        let fm = FileManager.default
        let files = ["xenith.toml", "src/lib.xen"]
        let same = files.allSatisfy { fm.contentsEqual(atPath: bundled.appendingPathComponent($0).path,
                                                       andPath: libraryDirectory.appendingPathComponent($0).path) }
        guard !same else { return }
        do {
            for file in files {
                let target = libraryDirectory.appendingPathComponent(file)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
                try fm.copyItem(at: bundled.appendingPathComponent(file), to: target)
            }
        } catch {
            Self.log.error("couldn't install the osxland library: \(error.localizedDescription, privacy: .public)")
        }
    }

    struct ProcessResult {
        var status: Int32
        var stdout: String
        var stderr: String
    }

    static func run(_ executable: URL, _ arguments: [String], in directory: URL, timeout: TimeInterval,
                    extraEnvironment: [String: String] = [:]) -> ProcessResult? {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = ProgramResolver.defaultSearchPaths().joined(separator: ":")
        for (key, value) in extraEnvironment { env[key] = value }
        process.environment = env
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        var outData = Data(), errData = Data()
        let group = DispatchGroup()
        group.enter(); group.enter()
        DispatchQueue.global().async { outData = out.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        do { try process.run() } catch {
            out.fileHandleForWriting.closeFile(); err.fileHandleForWriting.closeFile()
            group.wait()
            return ProcessResult(status: -1, stdout: "", stderr: error.localizedDescription)
        }
        if group.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            group.wait()
            return nil
        }
        process.waitUntilExit()
        return ProcessResult(status: process.terminationStatus,
                             stdout: String(decoding: outData, as: UTF8.self),
                             stderr: String(decoding: errData, as: UTF8.self))
    }
}
