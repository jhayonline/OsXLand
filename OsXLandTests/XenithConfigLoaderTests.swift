import Carbon.HIToolbox
import XCTest
@testable import OsXLand

final class XenithConfigLoaderTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        try XCTSkipIf(XenithConfigLoader.xenithExecutable() == nil, "xenith is not installed")
        root = FileManager.default.temporaryDirectory.appendingPathComponent("xenith-loader-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("config/src"),
                                                withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private var repoLibrary: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("xenith/osxland")
    }

    private func makeLoader(main: String) throws -> XenithConfigLoader {
        let library = root.appendingPathComponent("library dir/osxland")
        let config = root.appendingPathComponent("config")
        try """
        [package]
        name = "osxland-config"
        version = "0.1.0"
        edition = "2028"

        [dependencies]
        osxland = { path = "\(library.path)" }
        """.write(to: config.appendingPathComponent("xenith.toml"), atomically: true, encoding: .utf8)
        try main.write(to: config.appendingPathComponent("src/main.xen"), atomically: true, encoding: .utf8)
        let loader = XenithConfigLoader(configDirectory: config, libraryDirectory: library)
        loader.installLibrary(from: repoLibrary)
        return loader
    }

    func testARealConfigBuildsRunsAndTranslates() throws {
        let loader = try makeLoader(main: """
        grab { Config, Bind, Key, Direction, digit, emit } from "osxland";

        const TERMINAL: string = "com.mitchellh.ghostty";

        function main() -> i32 {
            return emit(Config {
                general: { gaps_in: 4 },
                binds: movement() + [{ mods: [Super], key: Return, action: App(TERMINAL) }],
            });
        }

        function movement() -> list<Bind> {
            let keys: list<tuple<Key, Direction>> = [(H, Left), (L, Right)];
            return keys.flat_map(fn(pair: tuple<Key, Direction>) -> list<Bind> => [
                { mods: [Super], key: pair[0], action: MoveFocus(pair[1]) },
            ]);
        }
        """)
        guard case let .loaded(settings, problems) = loader.load() else {
            return XCTFail("expected a loaded config, got \(String(describing: loader.load()))")
        }
        XCTAssertEqual(problems, [])
        XCTAssertEqual(settings.gapSize, 4)
        XCTAssertEqual(settings.outerPadding, 8)
        XCTAssertEqual(settings.focusBracketStyle, .lens)
        XCTAssertEqual(settings.keybinds.map(\.action),
                       [.focusDirection(.left), .focusDirection(.right), .launchApp(bundleID: "com.mitchellh.ghostty")])
    }

    func testACompileErrorIsReportedWithItsPlace() throws {
        let loader = try makeLoader(main: """
        grab { Config, emit } from "osxland";

        function main() -> i32 {
            return emit(Config { general: { gaps_ot: 4 } });
        }
        """)
        guard case let .failed(message) = loader.load() else { return XCTFail("expected a failure") }
        XCTAssertTrue(message.hasPrefix("main.xen:4:"), message)
        XCTAssertTrue(message.contains("gaps_out"), message)
    }

    func testNoConfigFolderMeansAbsent() {
        let loader = XenithConfigLoader(configDirectory: root.appendingPathComponent("nothing"),
                                        libraryDirectory: root.appendingPathComponent("lib"))
        XCTAssertEqual(loader.load(), .absent)
    }
}
