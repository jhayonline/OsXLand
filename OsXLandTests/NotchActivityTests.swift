import XCTest
@testable import OsXLand

final class NotchActivityTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 5000)
    private func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    private func tracker(_ samples: [(DeviceUse, TimeInterval)]) -> DeviceUseTracker {
        var tracker = DeviceUseTracker()
        for (use, s) in samples { tracker.sample(use, at: at(s)) }
        return tracker
    }

    func testHelpersAndDaemonsMapToTheirApp() {
        XCTAssertEqual(CallApps.app(for: "avconferenced"), "com.apple.FaceTime")
        XCTAssertEqual(CallApps.app(for: "com.google.Chrome.helper"), "com.google.Chrome")
        XCTAssertEqual(CallApps.app(for: "com.google.Chrome.canary.helper"), "com.google.Chrome.canary")
        XCTAssertEqual(CallApps.app(for: "us.zoom.xos"), "us.zoom.xos")
        XCTAssertEqual(CallApps.app(for: "com.example.Recorder"), "com.example.Recorder")
        XCTAssertTrue(CallApps.isCall("com.apple.Safari"))
        XCTAssertFalse(CallApps.isCall("com.example.Recorder"))
    }

    func testTwoReadingsChangeTheStateAndDateItFromTheFirst() {
        let mic = DeviceUse(camera: false, micApps: ["us.zoom.xos"])
        var t = DeviceUseTracker()
        XCTAssertFalse(t.sample(mic, at: at(0)))
        XCTAssertTrue(t.sample(mic, at: at(1)))
        XCTAssertEqual(t.micSince["us.zoom.xos"], at(0))
        XCTAssertFalse(t.sample(DeviceUse(), at: at(2)))
        XCTAssertFalse(t.sample(mic, at: at(3)))
        XCTAssertEqual(t.state, mic)
        XCTAssertTrue(t.sample(DeviceUse(), at: at(4)) == false && t.sample(DeviceUse(), at: at(5)))
        XCTAssertTrue(t.micSince.isEmpty)
    }

    func testACallingAppOnTheMicIsACallTimedFromWhenItStarted() {
        let t = tracker([(DeviceUse(camera: true, micApps: ["us.zoom.xos"]), 0),
                         (DeviceUse(camera: true, micApps: ["us.zoom.xos"]), 1)])
        XCTAssertEqual(NotchActivity.resolve(recordingSince: nil, devices: t, features: NotchActivityFeatures()),
                       .call(app: "us.zoom.xos", since: at(0), camera: true))
    }

    func testTheMicOrCameraOutsideACallShowsTheDevices() {
        let mic = tracker([(DeviceUse(camera: false, micApps: ["com.example.Recorder"]), 0),
                           (DeviceUse(camera: false, micApps: ["com.example.Recorder"]), 1)])
        XCTAssertEqual(NotchActivity.resolve(recordingSince: nil, devices: mic, features: NotchActivityFeatures()),
                       .devices(camera: false, microphone: true, app: "com.example.Recorder"))
        let camera = tracker([(DeviceUse(camera: true), 0), (DeviceUse(camera: true), 1)])
        XCTAssertEqual(NotchActivity.resolve(recordingSince: nil, devices: camera, features: NotchActivityFeatures()),
                       .devices(camera: true, microphone: false, app: nil))
        XCTAssertNil(NotchActivity.resolve(recordingSince: nil, devices: DeviceUseTracker(), features: NotchActivityFeatures()))
    }

    func testRecordingComesFirstThenTheCall() {
        let call = tracker([(DeviceUse(camera: false, micApps: ["com.apple.FaceTime"]), 0),
                            (DeviceUse(camera: false, micApps: ["com.apple.FaceTime"]), 1)])
        XCTAssertEqual(NotchActivity.resolve(recordingSince: at(9), devices: call, features: NotchActivityFeatures()),
                       .recording(since: at(9)))
        var noRecording = NotchActivityFeatures()
        noRecording.recording = false
        XCTAssertEqual(NotchActivity.resolve(recordingSince: at(9), devices: call, features: noRecording),
                       .call(app: "com.apple.FaceTime", since: at(0), camera: false))
    }

    func testSwitchesTurnEachPartOff() {
        let call = tracker([(DeviceUse(camera: true, micApps: ["com.apple.FaceTime"]), 0),
                            (DeviceUse(camera: true, micApps: ["com.apple.FaceTime"]), 1)])
        var features = NotchActivityFeatures()
        features.calls = false
        XCTAssertEqual(NotchActivity.resolve(recordingSince: nil, devices: call, features: features),
                       .devices(camera: true, microphone: true, app: "com.apple.FaceTime"))
        features.camera = false
        features.microphone = false
        XCTAssertNil(NotchActivity.resolve(recordingSince: nil, devices: call, features: features))
    }

    func testSystemDaemonsDoNotCountAsMicrophoneUsers() {
        XCTAssertFalse(CallApps.countsAsMicUser("pid 506", isApp: false))
        XCTAssertFalse(CallApps.countsAsMicUser("com.apple.CoreSpeech", isApp: false))
        XCTAssertTrue(CallApps.countsAsMicUser("avconferenced", isApp: false))
        XCTAssertTrue(CallApps.countsAsMicUser("us.zoom.xos", isApp: false))
        XCTAssertTrue(CallApps.countsAsMicUser("com.apple.VoiceMemos", isApp: true))
    }
}
