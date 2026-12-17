import XCTest
import UIKit
@testable import App8Engine

/// Screen `swipeToDismiss` (navigation.md, "A sheet that cannot be swiped away", 0.7.27):
/// the front screen of a presented stack sets `isModalInPresentation` on what was
/// presented; a push inside the sheet sets its own value; an expression is followed.
@MainActor
final class SwipeToDismissTests: XCTestCase {
    private typealias DS = SearchFillsBarTests.BundleDataSource

    private static func screen(_ id: String, _ extra: [String: Any] = [:]) -> [String: Any] {
        var content: [String: Any] = ["navigationBar": ["hidden": true], "children": [] as [Any]]
        content.merge(extra) { $1 }
        return ["type": "screen", "id": id, "content": content]
    }

    private static let envelope: [String: Any] = ["bundle": [
        "app": ["title": "T", "navigation": ["startFlow": "f", "flows": [["id": "f", "startScreen": "home"]]]],
        "styles": [], "components": [],
        "screens": [
            "home": screen("home"),
            "held": screen("held", ["swipeToDismiss": false]),
            "free": screen("free"),
            "draft": screen("draft", [
                "swipeToDismiss": "{{saved}}",
                "variables": ["saved": ["type": "boolean", "initialValue": false]],
                "onEvent": [["event": "appear", "action": [["type": "wait", "seconds": 1.5, "then": [["type": "updateVariable", "variableName": "saved", "value": true]]]]]]
            ])
        ]
    ] as [String: Any]]

    private var window: UIWindow!

    override func tearDown() async throws {
        window?.rootViewController = nil
        window = nil
    }

    private func start() async throws -> UIViewController {
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.makeKeyAndVisible()
        let instance = App8.instance(dataSource: try DS(envelope: Self.envelope))
        let root = try await instance.startApp()
        window.rootViewController = root
        window.layoutIfNeeded()
        for _ in 0..<6 { try await Task.sleep(nanoseconds: 100_000_000) }
        return root
    }

    private func post(_ type: NavigationRequestType) {
        NotificationCenter.default.post(name: .app8NavigationRequest, object: NavigationRequest(type: type))
    }

    private func tree(_ v: UIViewController, _ d: Int = 0) -> String { String(repeating: " ", count: d) + "\(type(of: v)) modal=\(v.isModalInPresentation) sd=\(String(describing: (v as? ScreenViewController)?.swipeToDismiss?())) | " + v.children.map { tree($0, d + 1) }.joined() }

    private func wait(_ seconds: Double = 1.0) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    func testFrontScreenHoldsTheSheetAndAPushInsideFreesIt() async throws {
        let root = try await start()
        post(.presentModal(screenId: "held", params: [:], style: .pageSheet, detents: nil, grabber: nil))
        try await wait()
        let presented = try XCTUnwrap(root.presentedViewController)
        XCTAssertTrue(presented.isModalInPresentation, "swipeToDismiss false holds the sheet: " + tree(presented))
        post(.push(screenId: "free", params: [:]))
        try await wait()
        XCTAssertFalse(presented.isModalInPresentation, "a push inside the sheet with the default frees it")
        // Back as the sheet's own stack does it (an isBack inside it).
        try XCTUnwrap(presented as? ModalViewController).popScreen()
        try await wait()
        XCTAssertTrue(presented.isModalInPresentation, "back on the root, its value counts again: " + tree(presented))
    }

    func testAnExpressionIsFollowedWhileTheSheetIsOpen() async throws {
        let root = try await start()
        post(.presentModal(screenId: "draft", params: [:], style: .pageSheet, detents: nil, grabber: nil))
        try await wait(1.0)
        let presented = try XCTUnwrap(root.presentedViewController)
        XCTAssertTrue(presented.isModalInPresentation, "unsaved: held: " + tree(presented))
        try await wait(1.5)
        XCTAssertFalse(presented.isModalInPresentation, "saved: free")
    }

    func testHeldResistanceIsARubberBand() {
        let a = ModalDismissBlock.resistance(100), b = ModalDismissBlock.resistance(200)
        XCTAssertEqual(b, 68, accuracy: 0.5, "200 pt moves the sheet 68 pt, as UIKit's page sheet on iOS 26")
        XCTAssertEqual(ModalDismissBlock.resistance(400), 102, accuracy: 0.5)
        XCTAssertGreaterThan(a, 0)
        XCTAssertLessThan(a, 100)
        XCTAssertGreaterThan(b, a)
        XCTAssertLessThan(b - a, a, "each further point moves the sheet less")
        XCTAssertEqual(ModalDismissBlock.resistance(0), 0)
    }
}
