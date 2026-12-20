@testable import Kino
import SwiftUI
import XCTest

@MainActor final class QueueTests: XCTestCase {
    private let player = Player()
    private var names: [String] { player.queue.items.map(\.lastPathComponent) }

    private func open(_ names: [String]) async throws {
        let folder = Bundle(for: QueueTests.self).resourceURL!.appending(path: "Clips")
        player.isMuted = true
        player.open(names.map { folder.appending(path: $0) })
        try await settle()
    }

    private func settle() async throws {
        for _ in 0..<300 where player.phase == .loading { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(player.phase, .ready)
    }

    override func tearDown() async throws { player.close() }

    func testOpeningOneFileQueuesOnlyThatFile() async throws {
        try await open(["av1.mkv"])
        XCTAssertEqual(names, ["av1.mkv"])
    }
}
