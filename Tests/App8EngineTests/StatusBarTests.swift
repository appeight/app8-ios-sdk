import XCTest
import UIKit
@testable import App8Engine

/// Screen `statusBar` (components/screen.md, 0.7.27): "light" and "dark" pick
/// the content colour, "hidden" hides the bar, and the containers ask the top
/// screen for both.
@MainActor
final class StatusBarTests: XCTestCase {
    typealias DS = SearchFillsBarTests.BundleDataSource

    private func screen(_ id: String, _ statusBar: String?) -> [String: Any] {
        var content: [String: Any] = ["navigationBar": ["title": id], "children": [] as [Any]]
        if let statusBar { content["statusBar"] = statusBar }
        return ["type": "screen", "id": id, "content": content]
    }

    private var window: UIWindow!
    private var instance: App8.Instance!

    override func tearDown() async throws {
        window?.rootViewController = nil
        window = nil
        instance = nil
    }

    private func all(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(all) }

    private func start(_ statusBar: String?) async throws -> (UIViewController, ScreenViewController) {
        let envelope: [String: Any] = ["bundle": [
            "app": ["title": "T", "navigation": ["startFlow": "f", "flows": [["id": "f", "startScreen": "home"]]]],
            "styles": [], "components": [], "screens": ["home": screen("home", statusBar)]
        ] as [String: Any]]
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.makeKeyAndVisible()
        instance = App8.instance(dataSource: try DS(envelope: envelope))
        let root = try await instance.startApp()
        window.rootViewController = root
        window.layoutIfNeeded()
        for _ in 0..<6 { try await Task.sleep(nanoseconds: 100_000_000) }
        let screen = try XCTUnwrap(all(window).compactMap { $0.next as? ScreenViewController }.first)
        return (root, screen)
    }

    /// The controller UIKit asks: follows `childForStatusBarStyle` / `…Hidden` from the root.
    private func asked(_ root: UIViewController, hidden: Bool) -> UIViewController {
        var vc = root
        while let next = hidden ? vc.childForStatusBarHidden : vc.childForStatusBarStyle, next !== vc { vc = next }
        return vc
    }

    func testLightDarkAndHidden() async throws {
        var (root, screen) = try await start("light")
        XCTAssertEqual(screen.preferredStatusBarStyle, .lightContent)
        XCTAssertTrue(asked(root, hidden: false) === screen, "the root asks the screen for the style")
        XCTAssertFalse(asked(root, hidden: true).prefersStatusBarHidden)
        (root, screen) = try await start("hidden")
        XCTAssertTrue(asked(root, hidden: true) === screen, "the root asks the screen whether the bar hides")
        XCTAssertTrue(screen.prefersStatusBarHidden)
        (root, screen) = try await start("dark")
        XCTAssertEqual(screen.preferredStatusBarStyle, .darkContent)
        (root, screen) = try await start("sideways")
        XCTAssertFalse(screen.prefersStatusBarHidden, "an unknown value is the default")
        XCTAssertEqual(screen.preferredStatusBarStyle, .default)
    }
}
