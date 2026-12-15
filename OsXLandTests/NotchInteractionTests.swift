import XCTest
@testable import OsXLand

final class NotchInteractionTests: XCTestCase {
    func testHoveringOpensTheSwitcherAfterTheDwell() {
        var n = NotchInteraction()
        XCTAssertEqual(n.handle(.pointerEntered), [.start(.hoverDwell, after: NotchInteraction.hoverDwell)])
        XCTAssertEqual(n.phase, .resting)
        n.handle(.timerFired(.hoverDwell))
        XCTAssertEqual(n.phase, .expanded)
    }

    func testPassingOverWithoutStayingDoesNotOpen() {
        var n = NotchInteraction()
        n.handle(.pointerEntered)
        XCTAssertEqual(n.handle(.pointerExited), [.cancel(.hoverDwell)])
        n.handle(.timerFired(.hoverDwell))
        XCTAssertEqual(n.phase, .resting)
    }

    func testLeavingClosesAfterTheGraceUnlessThePointerComesBack() {
        var n = NotchInteraction()
        n.handle(.clicked)
        n.handle(.pointerEntered)
        XCTAssertEqual(n.handle(.pointerExited), [.cancel(.hoverDwell), .start(.exitGrace, after: NotchInteraction.exitGrace)])
        XCTAssertEqual(n.handle(.pointerEntered), [.cancel(.exitGrace)])
        n.handle(.timerFired(.exitGrace))
        XCTAssertEqual(n.phase, .expanded, "back inside: stays open")

        n.handle(.pointerExited)
        n.handle(.timerFired(.exitGrace))
        XCTAssertEqual(n.phase, .resting)
    }

    func testAClickOpensAtOnceEvenWithHoverOff() {
        var n = NotchInteraction()
        n.opensOnHover = false
        XCTAssertEqual(n.handle(.pointerEntered), [])
        n.handle(.clicked)
        XCTAssertEqual(n.phase, .expanded)
        XCTAssertEqual(n.handle(.clicked), [], "a click inside the open switcher belongs to its buttons")
    }

    func testAClickOutsideCloses() {
        var n = NotchInteraction()
        XCTAssertEqual(n.handle(.clickedOutside), [], "nothing to close")
        n.handle(.clicked)
        n.handle(.clickedOutside)
        XCTAssertEqual(n.phase, .resting)
    }

    func testASwitchPeeksThenSettles() {
        var n = NotchInteraction()
        XCTAssertEqual(n.handle(.workspaceChanged), [.start(.peekEnd, after: NotchInteraction.peekDuration)])
        XCTAssertEqual(n.phase, .peeking)
        XCTAssertEqual(n.handle(.workspaceChanged), [.start(.peekEnd, after: NotchInteraction.peekDuration)])
        n.handle(.timerFired(.peekEnd))
        XCTAssertEqual(n.phase, .resting)
    }

    func testASwitchWhileOpenKeepsItOpen() {
        var n = NotchInteraction()
        n.handle(.clicked)
        XCTAssertEqual(n.handle(.workspaceChanged), [])
        n.handle(.timerFired(.peekEnd))
        XCTAssertEqual(n.phase, .expanded)
    }

    func testHoveringDuringAPeekOpensAndEndsThePeek() {
        var n = NotchInteraction()
        n.handle(.workspaceChanged)
        n.handle(.pointerEntered)
        XCTAssertEqual(n.handle(.timerFired(.hoverDwell)), [.cancel(.hoverDwell), .cancel(.peekEnd), .cancel(.exitGrace)])
        XCTAssertEqual(n.phase, .expanded)
    }

    func testLosingContentResetsEverything() {
        var n = NotchInteraction()
        n.handle(.clicked)
        XCTAssertEqual(n.handle(.contentCleared), [.cancel(.hoverDwell), .cancel(.peekEnd), .cancel(.exitGrace)])
        XCTAssertEqual(n.phase, .resting)
    }

    func testPresentationFollowsThePhase() {
        var n = NotchInteraction()
        XCTAssertEqual(n.presentation(hasContent: false), .rest)
        XCTAssertEqual(n.presentation(hasContent: true), .compact)
        n.handle(.workspaceChanged)
        XCTAssertEqual(n.presentation(hasContent: true), .peek)
        n.handle(.clicked)
        XCTAssertEqual(n.presentation(hasContent: true), .expanded)
        XCTAssertEqual(n.presentation(hasContent: false), .rest)
    }

    func testAFileDragOpensTheDropTargetAndLeavingClosesIt() {
        var n = NotchInteraction()
        n.handle(.fileDragEntered)
        XCTAssertEqual(n.phase, .dropping)
        XCTAssertEqual(n.presentation(hasContent: true), .drop)
        XCTAssertEqual(n.presentation(hasContent: false), .drop, "shows even with no workspace content")
        n.handle(.fileDragLeft)
        XCTAssertEqual(n.phase, .resting)
    }

    func testPointerAndTimersLeaveTheDropTargetAlone() {
        var n = NotchInteraction()
        n.handle(.fileDragEntered)
        XCTAssertEqual(n.handle(.pointerEntered), [])
        XCTAssertEqual(n.handle(.pointerExited), [])
        n.handle(.clicked)
        n.handle(.workspaceChanged)
        n.handle(.timerFired(.hoverDwell))
        n.handle(.contentCleared)
        XCTAssertEqual(n.phase, .dropping)
    }

    func testADragOverAScreenshotReturnsToItAfterwards() {
        var n = NotchInteraction()
        n.handle(.captureArrived)
        XCTAssertEqual(n.handle(.fileDragEntered),
                       [.cancel(.hoverDwell), .cancel(.peekEnd), .cancel(.exitGrace), .cancel(.captureEnd)])
        XCTAssertEqual(n.handle(.fileDragLeft), [.start(.captureEnd, after: NotchInteraction.captureLinger)])
        XCTAssertEqual(n.phase, .capturing)
        n.handle(.fileDragEntered)
        n.handle(.fileDragLeft)
        XCTAssertEqual(n.phase, .capturing)
    }

    func testADragOverTheOpenSwitcherClosesToRest() {
        var n = NotchInteraction()
        n.handle(.clicked)
        n.handle(.fileDragEntered)
        n.handle(.fileDragLeft)
        XCTAssertEqual(n.phase, .resting)
    }
}
