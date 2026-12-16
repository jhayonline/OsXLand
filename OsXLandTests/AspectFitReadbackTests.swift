import XCTest
@testable import OsXLand

final class AspectFitReadbackTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 33, width: 1512, height: 949)
    private let halfSlot = CGRect(x: 760, y: 41, width: 744, height: 933)

    private final class Player {
        var frame: CGRect
        var time: TimeInterval = 0
        var originShift: CGFloat = 0
        var sizeWrites = 0
        let sizeFor: (CGSize) -> CGSize
        init(_ frame: CGRect, sizeFor: @escaping (CGSize) -> CGSize) {
            self.frame = frame
            self.sizeFor = sizeFor
        }

        func io() -> FrameSizingIO {
            FrameSizingIO(
                setMessagingTimeout: { _, _ in .success },
                writeSize: { [unowned self] _, size, _ in
                    sizeWrites += 1; frame.size = sizeFor(size); return .success },
                writePosition: { [unowned self] _, position, _ in frame.origin = CGPoint(x: position.x + originShift, y: position.y); return .success },
                readPosition: { [unowned self] _, _ in (.success, frame.origin) },
                readSize: { [unowned self] _, _ in (.success, frame.size) },
                now: { [unowned self] in time },
                sleep: { [unowned self] in time += $0 },
                currentGeneration: { 1 })
        }
    }

    private static func videoRatio(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: (size.width * 9 / 16 + 64.5).rounded())
    }

    private func vlc(id: CGWindowID) -> HyprWindow {
        let window = makeWindow(id: id)
        window.bundleID = "org.videolan.vlc"
        return window
    }

    func testVLCTilesShortOfItsSlotWhenItKeepsTheVideoRatio() {
        let window = vlc(id: 76)
        let original = CGRect(x: 3, y: 37, width: 1172, height: 724)
        let player = Player(original, sizeFor: Self.videoRatio)

        let result = FrameReadbackPoller(generation: { 1 }, ioFactory: { _, _ in player.io() })
            .applyLayout([(window, halfSlot)], usableFrame: screen, gap: 8, generation: 1,
                         originalFrames: [76: original])

        XCTAssertEqual(result.verdict, .accepted)
        XCTAssertEqual(result.actualFrames[76], CGRect(x: 760, y: 41, width: 744, height: 483))
        XCTAssertTrue(result.observations.isEmpty)
        XCTAssertTrue(result.fixedSizes.isEmpty)
    }

    func testVLCIsAcceptedShortOnAFinalPass() {
        let window = vlc(id: 77)
        let player = Player(CGRect(x: 760, y: 41, width: 744, height: 483), sizeFor: Self.videoRatio)
        let full = CGRect(x: 8, y: 41, width: 1496, height: 933)

        let result = FrameReadbackPoller(generation: { 1 }, ioFactory: { _, _ in player.io() })
            .applyFinal([(window, full)], usableFrame: screen, gap: 8, generation: 1)

        XCTAssertEqual(result.verdict, .accepted)
        XCTAssertEqual(result.actualFrames[77]?.size, CGSize(width: 1496, height: 906))
    }

    func testAnotherAppThatStopsShortIsStillRefused() {
        let window = makeWindow(id: 78)
        window.bundleID = "com.example.player"
        let original = CGRect(x: 3, y: 37, width: 1172, height: 724)
        let player = Player(original, sizeFor: Self.videoRatio)

        let result = FrameReadbackPoller(generation: { 1 }, ioFactory: { _, _ in player.io() })
            .applyLayout([(window, halfSlot)], usableFrame: screen, gap: 8, generation: 1,
                         originalFrames: [78: original])

        XCTAssertEqual(result.verdict, .rejected(.geometryMismatch(78)))
    }

    func testVLCMayNotOvershootItsSlot() {
        let window = vlc(id: 79)
        let player = Player(halfSlot) { CGSize(width: $0.width + 120, height: $0.height - 200) }

        let result = FrameReadbackPoller(generation: { 1 }, ioFactory: { _, _ in player.io() })
            .applyFinal([(window, CGRect(x: 8, y: 41, width: 744, height: 933))],
                        usableFrame: screen, gap: 8, generation: 1)

        XCTAssertEqual(result.verdict, .rejected(.geometryMismatch(79)))
    }

    func testVLCMustStillStandOnItsSlotsOrigin() {
        let window = vlc(id: 81)
        let player = Player(halfSlot, sizeFor: Self.videoRatio)
        player.originShift = 40

        let result = FrameReadbackPoller(generation: { 1 }, ioFactory: { _, _ in player.io() })
            .applyFinal([(window, CGRect(x: 8, y: 41, width: 744, height: 933))],
                        usableFrame: screen, gap: 8, generation: 1)

        XCTAssertEqual(result.verdict, .rejected(.geometryMismatch(81)))
    }

    func testRestorationStaysStrictForVLC() {
        let window = vlc(id: 80)
        let player = Player(halfSlot, sizeFor: Self.videoRatio)

        let result = FrameReadbackPoller(generation: { 1 }, ioFactory: { _, _ in player.io() })
            .applyRestoration([(window, halfSlot)], usableFrame: screen, gap: 8, generation: 1)

        XCTAssertEqual(result.verdict, .rejected(.geometryMismatch(80)))
    }

    func testEveryListedPlayerKeepsItsAspectRatio() {
        for bundleID in ["org.videolan.vlc", "com.apple.QuickTimePlayerX", "com.colliderli.iina", "io.mpv"] {
            let window = makeWindow(id: 90)
            window.bundleID = bundleID
            XCTAssertTrue(window.keepsAspectRatio, bundleID)
        }
        XCTAssertFalse(makeWindow(id: 91).keepsAspectRatio)
    }

    func testAnAcceptedShortSizeIsRememberedWithItsTarget() {
        let window = vlc(id: 82)
        let original = CGRect(x: 3, y: 37, width: 1172, height: 724)
        let player = Player(original, sizeFor: Self.videoRatio)

        _ = FrameReadbackPoller(generation: { 1 }, ioFactory: { _, _ in player.io() })
            .applyLayout([(window, halfSlot)], usableFrame: screen, gap: 8, generation: 1,
                         originalFrames: [82: original])

        XCTAssertEqual(window.aspectFitTake,
                       AspectFitTake(target: halfSlot,
                                     actual: CGRect(x: 760, y: 41, width: 744, height: 483)))
    }

    func testAPlayerOnItsTakeIsAcceptedInPlaceWithoutAWrite() {
        let window = vlc(id: 83)
        let taken = CGRect(x: 760, y: 41, width: 744, height: 483)
        window.aspectFitTake = AspectFitTake(target: halfSlot, actual: taken)
        let player = Player(taken, sizeFor: Self.videoRatio)

        let result = FrameReadbackPoller(generation: { 1 }, ioFactory: { _, _ in player.io() })
            .applyLayout([(window, halfSlot)], usableFrame: screen, gap: 8, generation: 1,
                         originalFrames: [83: taken])

        XCTAssertEqual(result.verdict, .accepted)
        XCTAssertTrue(result.progress.verifiedInPlace)
        XCTAssertEqual(player.sizeWrites, 0)
    }

    func testANewTargetIsWrittenEvenWhenThePlayerStandsOnItsOldTake() {
        let window = vlc(id: 84)
        let taken = CGRect(x: 760, y: 41, width: 744, height: 483)
        window.aspectFitTake = AspectFitTake(target: halfSlot, actual: taken)
        let player = Player(taken, sizeFor: Self.videoRatio)
        let shorter = CGRect(x: 760, y: 41, width: 744, height: 833)

        let result = FrameReadbackPoller(generation: { 1 }, ioFactory: { _, _ in player.io() })
            .applyLayout([(window, shorter)], usableFrame: screen, gap: 8, generation: 1,
                         originalFrames: [84: taken])

        XCTAssertEqual(result.verdict, .accepted)
        XCTAssertFalse(result.progress.verifiedInPlace)
        XCTAssertGreaterThan(player.sizeWrites, 0)
        XCTAssertEqual(window.aspectFitTake?.target, shorter)
    }

    func testAnotherAppIsNeverAcceptedInPlaceFromAShortFrame() {
        let window = makeWindow(id: 85)
        window.bundleID = "com.example.player"
        let taken = CGRect(x: 760, y: 41, width: 744, height: 483)
        window.aspectFitTake = AspectFitTake(target: halfSlot, actual: taken)
        let player = Player(taken) { $0 }

        let result = FrameReadbackPoller(generation: { 1 }, ioFactory: { _, _ in player.io() })
            .applyLayout([(window, halfSlot)], usableFrame: screen, gap: 8, generation: 1,
                         originalFrames: [85: taken])

        XCTAssertEqual(result.verdict, .accepted)
        XCTAssertFalse(result.progress.verifiedInPlace)
        XCTAssertEqual(player.frame, halfSlot)
    }
}
