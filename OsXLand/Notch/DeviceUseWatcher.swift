import AppKit
import CoreAudio
import CoreMediaIO

final class DeviceUseWatcher {
    static let interval: TimeInterval = 1

    var onChange: (DeviceUseTracker) -> Void = { _ in }
    private(set) var tracker = DeviceUseTracker()
    private var timer: Timer?
    private var lastLogged = DeviceUse()

    private typealias ResponsiblePID = @convention(c) (pid_t) -> pid_t
    private static let responsiblePID: ResponsiblePID? = dlsym(UnsafeMutableRawPointer(bitPattern: -2),
                                                               "responsibility_get_pid_responsible_for_pid")
        .map { unsafeBitCast($0, to: ResponsiblePID.self) }

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in self?.poll() }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        poll()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        guard tracker.state != DeviceUse() else { return }
        tracker = DeviceUseTracker()
        lastLogged = DeviceUse()
        onChange(tracker)
    }

    private func poll() {
        let raw = DeviceUse(camera: Self.cameraInUse(), micApps: Set(Self.micUsers().filter(\.counts).map(\.app)))
        guard tracker.sample(raw, at: Date()) else { return }
        log(tracker.state)
        onChange(tracker)
    }

    private func log(_ use: DeviceUse) {
        if use.camera != lastLogged.camera {
            hyprLog(.notice, .notch, "camera \(use.camera ? "in use" : "off")")
        }
        if use.micApps != lastLogged.micApps {
            let users = Self.micUsers().map { "\($0.app) (pid \($0.pid), \($0.raw)\($0.counts ? "" : ", ignored"))" }
            hyprLog(.notice, .notch, use.micApps.isEmpty ? "microphone off" : "microphone in use by \(users.joined(separator: ", "))")
        }
        lastLogged = use
    }

    private struct MicUser {
        let pid: pid_t
        let raw: String
        let app: String
        let counts: Bool
    }

    private static func micUsers() -> [MicUser] {
        let own = ProcessInfo.processInfo.processIdentifier
        return audioObjects(kAudioHardwarePropertyProcessObjectList, of: AudioObjectID(kAudioObjectSystemObject))
            .filter { uint32(kAudioProcessPropertyIsRunningInput, of: $0) == 1 }
            .compactMap { process -> MicUser? in
                guard let pid = processID(process), pid != own else { return nil }
                let raw = identifier(pid: pid, process: process)
                return MicUser(pid: pid, raw: raw, app: CallApps.app(for: raw),
                               counts: CallApps.countsAsMicUser(raw, isApp: isApp(pid)))
            }
    }

    private static func isApp(_ pid: pid_t) -> Bool {
        let responsible = responsiblePID?(pid) ?? pid
        return [pid, responsible].contains { candidate in
            guard candidate > 0, let app = NSRunningApplication(processIdentifier: candidate) else { return false }
            return app.activationPolicy != .prohibited
        }
    }

    private static func identifier(pid: pid_t, process: AudioObjectID) -> String {
        if let responsible = responsiblePID?(pid), responsible > 0, responsible != pid,
           let id = NSRunningApplication(processIdentifier: responsible)?.bundleIdentifier {
            return id
        }
        if let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier { return id }
        if let id = string(kAudioProcessPropertyBundleID, of: process), !id.isEmpty { return id }
        var name = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &name, UInt32(name.count)) > 0 else { return "pid \(pid)" }
        return String(cString: name)
    }

    private static func cameraInUse() -> Bool {
        cameras().contains { camera in
            var address = cmioAddress(CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere))
            var running: UInt32 = 0
            var used: UInt32 = 0
            let status = CMIOObjectGetPropertyData(camera, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size),
                                                   &used, &running)
            return status == noErr && running != 0
        }
    }

    private static func cameras() -> [CMIOObjectID] {
        var address = cmioAddress(CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices))
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &ids) == noErr else { return [] }
        return ids
    }

    private static func cmioAddress(_ selector: CMIOObjectPropertySelector) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: selector,
                                  mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    private static func audioAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func audioObjects(_ selector: AudioObjectPropertySelector, of object: AudioObjectID) -> [AudioObjectID] {
        var address = audioAddress(selector)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private static func uint32(_ selector: AudioObjectPropertySelector, of object: AudioObjectID) -> UInt32? {
        var address = audioAddress(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func processID(_ object: AudioObjectID) -> pid_t? {
        var address = audioAddress(kAudioProcessPropertyPID)
        var pid: pid_t = -1
        var size = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &pid) == noErr, pid > 0 else { return nil }
        return pid
    }

    private static func string(_ selector: AudioObjectPropertySelector, of object: AudioObjectID) -> String? {
        var address = audioAddress(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
}
