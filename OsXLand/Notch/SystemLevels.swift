import AppKit
import AudioToolbox
import CoreAudio
import IOKit.ps

struct NotchFeatures: Equatable {
    var media = true
    var calendar = true
    var volume = true
    var brightness = true
    var battery = true
    var recording = true
    var calls = true
    var camera = true
    var microphone = true
    var timer = true
    var downloads = true
    var tray = true
    var lock = true
    var haptics = true

    var activity: NotchActivityFeatures {
        NotchActivityFeatures(recording: recording, calls: calls, camera: camera, microphone: microphone,
                              timer: timer, downloads: downloads)
    }

    var watchesDevices: Bool { calls || camera || microphone }

    var summary: String {
        [("media", media), ("calendar", calendar), ("volume", volume), ("brightness", brightness), ("battery", battery),
         ("recording", recording), ("calls", calls), ("camera", camera), ("microphone", microphone),
         ("timer", timer), ("downloads", downloads), ("tray", tray), ("lock", lock), ("haptics", haptics)]
            .map { "\($0.0) \($0.1 ? "on" : "off")" }.joined(separator: ", ")
    }
}

enum NotchHUD: Equatable {
    case volume(level: Double, muted: Bool)
    case brightness(level: Double)
    case battery(BatteryEvent, percent: Int)

    var duration: TimeInterval {
        if case .battery = self { return 3.5 }
        return 1.6
    }
}

enum LevelStep {
    static let normal = 1.0 / 16
    static let fine = 1.0 / 64

    static func step(_ level: Double, up: Bool, fine: Bool) -> Double {
        let size = fine ? Self.fine : normal
        let snapped = (level / size).rounded() * size
        let next = up ? snapped + size : snapped - size
        return min(1, max(0, (next / size).rounded() * size))
    }
}

enum MediaKey: Equatable {
    case volumeUp
    case volumeDown
    case mute
    case brightnessUp
    case brightnessDown

    static func decode(data1: Int) -> (key: MediaKey, down: Bool, repeating: Bool)? {
        let code = (data1 & 0xFFFF_0000) >> 16
        let flags = data1 & 0xFFFF
        let state = (flags & 0xFF00) >> 8
        let key: MediaKey
        switch code {
        case 0: key = .volumeUp
        case 1: key = .volumeDown
        case 7: key = .mute
        case 2: key = .brightnessUp
        case 3: key = .brightnessDown
        default: return nil
        }
        return (key, state == 0x0A, flags & 0x1 != 0)
    }

    var isVolume: Bool { self == .volumeUp || self == .volumeDown || self == .mute }
}

final class VolumeControl {
    var onDeviceChange: () -> Void = {}

    private var device = AudioObjectID(kAudioObjectUnknown)
    private var listening = false

    private static let volumeAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    private static let muteAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyMute,
        mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    private static let defaultDeviceAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)

    private lazy var deviceListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        DispatchQueue.main.async { self?.follow() }
    }

    func start() {
        guard !listening else { return }
        listening = true
        var address = Self.defaultDeviceAddress
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, deviceListener)
        follow()
    }

    func stop() {
        guard listening else { return }
        listening = false
        var address = Self.defaultDeviceAddress
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, deviceListener)
        device = AudioObjectID(kAudioObjectUnknown)
    }

    var canSet: Bool {
        var address = Self.volumeAddress
        var settable: DarwinBoolean = false
        guard device != kAudioObjectUnknown,
              AudioObjectIsPropertySettable(device, &address, &settable) == noErr else { return false }
        return settable.boolValue
    }

    var level: Double {
        var address = Self.volumeAddress
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return 0 }
        return Double(value)
    }

    var muted: Bool {
        var address = Self.muteAddress
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectHasProperty(device, &address),
              AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return false }
        return value != 0
    }

    func set(level: Double) {
        var address = Self.volumeAddress
        var value = Float32(min(1, max(0, level)))
        AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
        if level > 0, muted { set(muted: false) }
    }

    func set(muted: Bool) {
        var address = Self.muteAddress
        guard AudioObjectHasProperty(device, &address) else { return }
        var value: UInt32 = muted ? 1 : 0
        AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }

    private func follow() {
        device = AudioObjectID(kAudioObjectUnknown)
        defer { onDeviceChange() }
        var address = Self.defaultDeviceAddress
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr
        else { return }
        device = id
    }
}

enum BrightnessControl {
    private typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetLevel = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private static let calls: (Get, SetLevel)? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW),
              let get = dlsym(handle, "DisplayServicesGetBrightness"),
              let set = dlsym(handle, "DisplayServicesSetBrightness") else { return nil }
        return (unsafeBitCast(get, to: Get.self), unsafeBitCast(set, to: SetLevel.self))
    }()

    static var builtInDisplay: CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return nil }
        return ids.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 }
    }

    static func level() -> Double? {
        guard let (get, _) = calls, let display = builtInDisplay else { return nil }
        var value: Float = 0
        guard get(display, &value) == 0 else { return nil }
        return Double(value)
    }

    static func set(_ level: Double) -> Bool {
        guard let (_, set) = calls, let display = builtInDisplay else { return false }
        return set(display, Float(min(1, max(0, level)))) == 0
    }
}

struct BatteryState: Equatable {
    var percent: Int
    var onAC: Bool
    var charging: Bool
    var charged: Bool
}

enum BatteryEvent: Equatable {
    case pluggedIn
    case charged
    case low

    static let lowThresholds = [20, 10, 5]

    static func change(from old: BatteryState?, to new: BatteryState) -> BatteryEvent? {
        guard let old else { return nil }
        if !old.onAC && new.onAC { return new.charged ? .charged : .pluggedIn }
        if new.onAC && new.charged && !old.charged { return .charged }
        if !new.onAC, lowThresholds.contains(where: { old.percent > $0 && new.percent <= $0 }) { return .low }
        return nil
    }
}

final class BatteryMonitor {
    var onEvent: (BatteryEvent, BatteryState) -> Void = { _, _ in }

    private var source: CFRunLoopSource?
    private var last: BatteryState?

    func start() {
        guard source == nil else { return }
        last = Self.read()
        let context = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        guard let made = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            Unmanaged<BatteryMonitor>.fromOpaque(context).takeUnretainedValue().changed()
        }, context)?.takeRetainedValue() else { return }
        source = made
        CFRunLoopAddSource(CFRunLoopGetMain(), made, .defaultMode)
        if let last { hyprLog(.notice, .notch, "battery \(last.percent)%\(last.onAC ? " on power" : "")") }
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode) }
        source = nil
    }

    private func changed() {
        guard let now = Self.read() else { return }
        let event = BatteryEvent.change(from: last, to: now)
        last = now
        if let event {
            hyprLog(.notice, .notch, "battery \(event) at \(now.percent)%")
            onEvent(event, now)
        }
    }

    static func read() -> BatteryState? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            let current = description[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = description[kIOPSMaxCapacityKey] as? Int ?? 100
            let onAC = description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            let charging = description[kIOPSIsChargingKey] as? Bool ?? false
            let charged = description[kIOPSIsChargedKey] as? Bool ?? false
            let percent = max > 0 ? Int((Double(current) / Double(max) * 100).rounded()) : current
            return BatteryState(percent: percent, onAC: onAC, charging: charging, charged: charged)
        }
        return nil
    }
}
