import SwiftUI
import XCTest
@testable import OsXLand

final class NotchTimerTests: XCTestCase {
    func testDurationsParse() {
        XCTAssertEqual(TimerDuration.parse("25m"), 1500)
        XCTAssertEqual(TimerDuration.parse("90s"), 90)
        XCTAssertEqual(TimerDuration.parse("1h30m"), 5400)
        XCTAssertEqual(TimerDuration.parse("5"), 300)
        XCTAssertEqual(TimerDuration.parse("1.5"), 90)
        XCTAssertEqual(TimerDuration.parse("2:30"), 150)
        XCTAssertEqual(TimerDuration.parse("1:00:00"), 3600)
        XCTAssertEqual(TimerDuration.parse(" 10M "), 600)
        for bad in ["", "m", "5x", "1:75", "0", "25h", "abc", "-5", "1h30"] {
            XCTAssertNil(TimerDuration.parse(bad), bad)
        }
    }

    func testDescribe() {
        XCTAssertEqual(TimerDuration.describe(1500), "25 min")
        XCTAssertEqual(TimerDuration.describe(5430), "1 h 30 min 30 s")
        XCTAssertEqual(TimerDuration.describe(45), "45 s")
    }

    func testCountdown() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let timer = NotchTimerState(start: start, duration: 300)
        XCTAssertEqual(timer.clockText(at: start), "5:00")
        XCTAssertEqual(timer.clockText(at: start.addingTimeInterval(0.4)), "5:00")
        XCTAssertEqual(timer.clockText(at: start.addingTimeInterval(61)), "3:59")
        XCTAssertEqual(timer.remaining(at: start.addingTimeInterval(400)), 0)
        XCTAssertEqual(timer.progress(at: start.addingTimeInterval(150)), 0.5)
        XCTAssertEqual(timer.adding(60).duration, 360)
        XCTAssertEqual(timer.adding(1e9).duration, NotchTimerState.longest)
    }
}

final class NotchDownloadTests: XCTestCase {
    func testSummaryWeighsBySizeAndNamesTheOldest() {
        let items = [DownloadItem(id: 2, name: "b.zip", completed: 50, total: 100),
                     DownloadItem(id: 1, name: "a.dmg", completed: 0, total: 300),
                     DownloadItem(id: 3, name: "c", completed: 10, total: -1)]
        let summary = DownloadSummary.make(items)
        XCTAssertEqual(summary?.count, 3)
        XCTAssertEqual(summary?.name, "a.dmg")
        XCTAssertEqual(summary?.fraction ?? -1, 50.0 / 400, accuracy: 1e-9)
        XCTAssertEqual(summary?.percentText, "12%")
        XCTAssertNil(DownloadSummary.make([]))
        XCTAssertNil(DownloadSummary.make([DownloadItem(id: 1, name: "x", completed: 3, total: 0)])?.fraction)
    }

    func testPartialExtensionsAreDropped() {
        XCTAssertEqual(DownloadSummary.displayName(URL(fileURLWithPath: "/d/Movie.mp4.download")), "Movie.mp4")
        XCTAssertEqual(DownloadSummary.displayName(URL(fileURLWithPath: "/d/a.zip.crdownload")), "a.zip")
        XCTAssertEqual(DownloadSummary.displayName(URL(fileURLWithPath: "/d/a.tar.gz.part")), "a.tar.gz")
        XCTAssertEqual(DownloadSummary.displayName(URL(fileURLWithPath: "/d/report.pdf")), "report.pdf")
    }
}

final class FileTrayTests: XCTestCase {
    private func url(_ name: String) -> URL { URL(fileURLWithPath: "/tmp/tray/\(name)") }

    func testNewestFirstWithoutDuplicates() {
        var tray = FileTray()
        tray.add([url("a"), url("b")])
        tray.add([url("c"), url("a")])
        XCTAssertEqual(tray.items.map(\.lastPathComponent), ["c", "a", "b"])
        tray.remove(url("a"))
        XCTAssertEqual(tray.items.map(\.lastPathComponent), ["c", "b"])
        tray.clear()
        XCTAssertTrue(tray.items.isEmpty)
    }

    func testLimitDropsTheOldest() {
        var tray = FileTray()
        tray.add((1...20).map { url("\($0)") })
        XCTAssertEqual(tray.items.count, FileTray.limit)
        XCTAssertEqual(tray.items.first?.lastPathComponent, "1")
    }

    func testPruneAndRoundTrip() throws {
        var tray = FileTray()
        tray.add([url("keep"), url("gone")])
        XCTAssertTrue(tray.prune { $0.lastPathComponent != "gone" })
        XCTAssertFalse(tray.prune { _ in true })
        let back = try JSONDecoder().decode(FileTray.self, from: JSONEncoder().encode(tray))
        XCTAssertEqual(back, tray)
    }

    func testStoreSavesAndSkipsMissingFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("note.txt")
        try Data("x".utf8).write(to: file)
        let storeURL = folder.appendingPathComponent("tray.json")
        let store = FileTrayStore(url: storeURL)
        XCTAssertEqual(store.add([file, folder.appendingPathComponent("missing.txt")]), 1)
        XCTAssertEqual(FileTrayStore(url: storeURL).tray.items, [file.standardizedFileURL])
        try FileManager.default.removeItem(at: file)
        XCTAssertTrue(FileTrayStore(url: storeURL).tray.items.isEmpty)
    }
}

final class NotchFeelTests: XCTestCase {
    func testRubberBandResistsAndNeverPassesItsLimit() {
        XCTAssertEqual(RubberBand.stretch(0, limit: 30), 0)
        XCTAssertEqual(RubberBand.stretch(-10, limit: 30), 0)
        let small = RubberBand.stretch(10, limit: 30), big = RubberBand.stretch(1000, limit: 30)
        XCTAssertLessThan(small, 10)
        XCTAssertGreaterThan(big, small)
        XCTAssertLessThan(big, 30)
    }

    func testPullDownPastTheThresholdOpensOnce() {
        var pull = NotchPull()
        pull.begin(expanded: false)
        XCTAssertFalse(pull.move(fingersDown: 20))
        XCTAssertGreaterThan(pull.stretch, 0)
        XCTAssertTrue(pull.move(fingersDown: 10))
        XCTAssertFalse(pull.move(fingersDown: 10))
        XCTAssertEqual(pull.end(), .open)
        XCTAssertFalse(pull.active)
    }

    func testShortOrBackwardPullsDoNothing() {
        var pull = NotchPull()
        pull.begin(expanded: false)
        pull.move(fingersDown: 40)
        pull.move(fingersDown: -30)
        XCTAssertEqual(pull.end(), .none)
        pull.begin(expanded: false)
        pull.move(fingersDown: -50)
        XCTAssertEqual(pull.stretch, 0)
        XCTAssertEqual(pull.end(), .none)
    }

    func testPushUpClosesAnOpenNotchAndShrinksIt() {
        var pull = NotchPull()
        pull.begin(expanded: true)
        pull.move(fingersDown: -35)
        XCTAssertLessThan(pull.stretch, 0)
        XCTAssertEqual(pull.end(), .close)
    }

    func testOnboardingPagesAndItsFlag() throws {
        var tour = NotchOnboarding()
        XCTAssertEqual(tour.current, NotchOnboarding.pages[0])
        for _ in 1..<NotchOnboarding.pages.count { XCTAssertTrue(tour.next()) }
        XCTAssertTrue(tour.isLast)
        XCTAssertFalse(tour.next())
        let suite = "NotchFeelTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(NotchOnboarding.shouldShow(defaults: defaults))
        NotchOnboarding.markDone(defaults: defaults)
        XCTAssertFalse(NotchOnboarding.shouldShow(defaults: defaults))
    }

    func testDropZones() {
        XCTAssertEqual(NotchDropZone.zone(pointerX: 10, midX: 50, airDrop: true, tray: true), .airDrop)
        XCTAssertEqual(NotchDropZone.zone(pointerX: 60, midX: 50, airDrop: true, tray: true), .tray)
        XCTAssertEqual(NotchDropZone.zone(pointerX: 10, midX: 50, airDrop: false, tray: true), .tray)
        XCTAssertEqual(NotchDropZone.zone(pointerX: 90, midX: 50, airDrop: true, tray: false), .airDrop)
        XCTAssertNil(NotchDropZone.zone(pointerX: 10, midX: 50, airDrop: false, tray: false))
    }
}

final class NotchActivityStackTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 9000)

    private func tracker(_ use: DeviceUse) -> DeviceUseTracker {
        var tracker = DeviceUseTracker()
        tracker.sample(use, at: t0)
        tracker.sample(use, at: t0.addingTimeInterval(1))
        return tracker
    }

    func testOrderIsRecordingCallTimerDownload() {
        let timer = NotchTimerState(start: t0, duration: 60)
        let download = DownloadSummary(count: 1, fraction: 0.5, name: "a")
        let stack = NotchActivity.stack(recordingSince: t0, devices: tracker(DeviceUse(camera: false, micApps: ["us.zoom.xos"])),
                                        timer: timer, downloads: download, features: NotchActivityFeatures())
        XCTAssertEqual(stack, [.recording(since: t0), .call(app: "us.zoom.xos", since: t0, camera: false),
                               .timer(timer), .download(download)])
    }

    func testTimerAndDownloadsCanBeTurnedOff() {
        var features = NotchActivityFeatures()
        features.timer = false
        features.downloads = false
        let stack = NotchActivity.stack(recordingSince: nil, devices: DeviceUseTracker(),
                                        timer: NotchTimerState(start: t0, duration: 5),
                                        downloads: DownloadSummary(count: 1, fraction: nil, name: "a"), features: features)
        XCTAssertTrue(stack.isEmpty)
    }
}

final class NotchOnboardingInteractionTests: XCTestCase {
    func testOnboardingHoldsUntilFinished() {
        var interaction = NotchInteraction()
        interaction.handle(.onboardingShown)
        XCTAssertEqual(interaction.presentation(hasContent: false), .onboarding)
        for event: NotchInteraction.Event in [.pointerEntered, .pointerExited, .clicked, .clickedOutside, .toggled,
                                              .workspaceChanged, .captureArrived, .fileDragEntered, .hudShown(1),
                                              .noticeShown(1), .contentCleared] {
            interaction.handle(event)
            XCTAssertEqual(interaction.phase, .onboarding, "\(event)")
        }
        interaction.handle(.onboardingFinished)
        XCTAssertEqual(interaction.phase, .resting)
        XCTAssertEqual(interaction.presentation(hasContent: true), .compact)
    }

    func testLeavingAfterTheTourLetsTheNextNoticeTimeOut() {
        var interaction = NotchInteraction()
        interaction.handle(.onboardingShown)
        interaction.handle(.pointerEntered)
        interaction.handle(.onboardingFinished)
        interaction.handle(.pointerExited)
        let effects = interaction.handle(.noticeShown(2.5))
        XCTAssertTrue(effects.contains(.start(.noticeEnd, after: 2.5)))
    }
}

final class NotchLayoutExtrasTests: XCTestCase {
    private let pill = NotchGeometry.measure(.init(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                                                    visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                                                    safeAreaTop: 0, auxiliaryLeftWidth: nil, auxiliaryRightWidth: nil))

    func testTheShelfAndTwoDropTargetsGrowTheirShapesAndThePanelHoldsThem() {
        var layout = NotchLayout(geometry: pill)
        let full = layout.bodySize(.expanded)
        layout.shelf = false
        XCTAssertEqual(full.height - layout.bodySize(.expanded).height, NotchLayout.shelfHeight)
        let one = layout.bodySize(.drop).width
        layout.dropTargets = 2
        XCTAssertGreaterThan(layout.bodySize(.drop).width, one)
        let panel = NotchLayout(geometry: pill).panelFrame()
        for presentation in [NotchPresentation.expanded, .drop, .onboarding, .notice, .capture] {
            XCTAssertTrue(panel.contains(layout.shapeFrame(presentation)), "\(presentation)")
        }
    }
}

@MainActor
final class NotchOpenPanelFitTests: XCTestCase {
    private let geometry = NotchGeometry.measure(.init(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                                       visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 949),
                                                       safeAreaTop: 32, auxiliaryLeftWidth: 663.5,
                                                       auxiliaryRightWidth: 663.5))

    private var track: NowPlaying {
        NowPlaying(title: "GPUI Rust Tutorial: Build a Native Pomodoro", artist: "Codynn", album: "",
                   duration: 11461, elapsed: 6370, stamp: Date(), rate: 1, isPlaying: true,
                   appBundleID: "com.apple.Safari")
    }

    private func agenda(events: Int) -> NotchAgenda {
        let now = Date()
        let calendar = Calendar.current
        let days = NotchAgenda.days(around: now, calendar: calendar, busy: [calendar.startOfDay(for: now)])
        let list = (0..<events).map {
            NotchAgenda.Event(id: "\($0)", title: "Design review with the whole team", start: now,
                              end: now.addingTimeInterval(3600), allDay: false, color: .systemBlue)
        }
        return NotchAgenda(access: .granted, month: "Dec", days: days, events: list)
    }

    private func fitting<V: View>(_ view: V) -> CGSize { NSHostingView(rootView: view).fittingSize }

    func testThePlayerTheCalendarAndTheShelfFitTheOpenPanel() {
        let room = NotchLayout.expandedExtraHeight
        XCTAssertLessThanOrEqual(fitting(NotchMediaPanel(track: track, artwork: nil, onCommand: { _ in })).height, room)
        XCTAssertLessThanOrEqual(
            fitting(NotchCalendarPanel(agenda: agenda(events: NotchAgenda.shownEvents))).height, room)

        var tray = FileTray()
        _ = tray.add([URL(fileURLWithPath: "/etc/hosts")])
        for tray in [FileTray(), tray] {
            let shelf = NotchShelf(timer: nil, showsTimer: true, tray: tray, showsTray: true,
                                   onTimer: { _ in }, onTray: { _ in })
            XCTAssertLessThanOrEqual(fitting(shelf.fixedSize(horizontal: false, vertical: true)).height,
                                     NotchLayout.shelfHeight)
        }
    }

    func testRenderTheNotchForReview() throws {
        guard let folder = ProcessInfo.processInfo.environment["OSXLAND_RENDER_DIR"] else {
            throw XCTSkip("set OSXLAND_RENDER_DIR to write the images")
        }
        for (name, presentation, events) in [("open", NotchPresentation.expanded, 0), ("open-events", .expanded, 2),
                                             ("closed", .compact, 0)] {
            let model = NotchViewModel(layout: NotchLayout(geometry: geometry))
            model.media = presentation == .expanded ? track : nil
            model.agenda = agenda(events: events)
            model.content = NotchContent(workspace: 1, workspaceName: nil, windowCount: 1,
                                         focusedApp: .init(name: "Safari", bundleID: "com.apple.Safari"),
                                         isFocusedScreen: true, slots: [], scratchpadUp: false)
            model.presentation = presentation
            let host = NSHostingView(rootView: NotchView(model: model).background(Color.gray))
            host.frame = CGRect(origin: .zero, size: model.layout.panelFrame().size)
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: folder).appendingPathComponent("notch-\(name).png"))
        }
    }
}

@MainActor
final class GooeyBubbleRenderTests: XCTestCase {
    private func alpha(_ image: CGImage, x: Int, y: Int) -> UInt8 {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return pixel[3]
    }

    private func render(progress: CGFloat) throws -> CGImage {
        let view = GooeyBubble(progress: progress, pill: CGSize(width: 112, height: 22), diameter: 22)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try XCTUnwrap(renderer.cgImage)
        if let folder = ProcessInfo.processInfo.environment["OSXLAND_RENDER_DIR"] {
            let url = URL(fileURLWithPath: folder).appendingPathComponent("gooey-\(Int(progress * 100)).png")
            let rep = NSBitmapImageRep(cgImage: image)
            try rep.representation(using: .png, properties: [:])?.write(to: url)
        }
        return image
    }

    func testTheBubbleSitsBesideThePillAndOnlyBridgesWhileClose() throws {
        let m = Int(GooeyGeometry.margin)
        let midY = Int(GooeyGeometry.canvasSize(pill: CGSize(width: 112, height: 22), diameter: 22).height / 2)
        let apart = try render(progress: 1)
        let bubbleX = m + Int(GooeyGeometry.bubbleCenterX(pillWidth: 112, diameter: 22, progress: 1))
        XCTAssertGreaterThan(alpha(apart, x: m + 56, y: midY), 200, "pill")
        XCTAssertGreaterThan(alpha(apart, x: bubbleX, y: midY), 200, "bubble")
        XCTAssertLessThan(alpha(apart, x: m + 112 + 4, y: midY - 8), 60, "gap above the middle once apart")

        let close = try render(progress: 0.75)
        let gapX = m + 112 + 1
        XCTAssertGreaterThan(alpha(close, x: gapX, y: midY), 200, "bridge while close")
    }
}

final class NotchDropAndPromptTests: XCTestCase {
    func testOnlyANewDragWithFilesCounts() {
        var watch = FileDragWatch()
        XCTAssertEqual(watch.files(change: 5) { 2 }, 0, "nothing settled yet")
        watch.mouseUp(change: 5)
        XCTAssertEqual(watch.files(change: 5) { 2 }, 0, "an old drag's pasteboard")
        var reads = 0
        XCTAssertEqual(watch.files(change: 6) { reads += 1; return 2 }, 2)
        XCTAssertEqual(watch.files(change: 6) { reads += 1; return 2 }, 2)
        XCTAssertEqual(reads, 1, "the pasteboard is read once per drag")
        watch.mouseUp(change: 6)
        XCTAssertEqual(watch.files(change: 6) { 2 }, 0, "after the drop the same pasteboard is old")
        XCTAssertEqual(watch.files(change: 7) { 0 }, 0, "a drag without files")
    }

    func testTheApproachZoneReachesBelowTheNotch() {
        let notched = NotchGeometry.measure(.init(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                                  visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 949),
                                                  safeAreaTop: 32, auxiliaryLeftWidth: 663, auxiliaryRightWidth: 663))
        var layout = NotchLayout(geometry: notched)
        layout.dropTargets = 2
        let zone = FileDragWatch.approachZone(layout)
        XCTAssertTrue(zone.contains(layout.geometry.rest.origin))
        XCTAssertLessThan(zone.minY, layout.geometry.rest.minY - 60)
        XCTAssertGreaterThan(zone.width, layout.geometry.rest.width * 2)
    }

    func testPromptWindows() {
        XCTAssertTrue(AuthPromptWindow(owner: "coreautha", layer: 1000, alpha: 1).isPrompt)
        XCTAssertTrue(AuthPromptWindow(owner: "SecurityAgent", layer: 1000, alpha: 1).isPrompt)
        XCTAssertFalse(AuthPromptWindow(owner: "coreautha", layer: 0, alpha: 1).isPrompt)
        XCTAssertFalse(AuthPromptWindow(owner: "coreautha", layer: 1000, alpha: 0).isPrompt)
        XCTAssertFalse(AuthPromptWindow(owner: "Finder", layer: 1000, alpha: 1).isPrompt)
        XCTAssertFalse(AuthPromptWindow(owner: nil, layer: 1000, alpha: 1).isPrompt)
    }
}
