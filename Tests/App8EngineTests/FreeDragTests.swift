import XCTest
import UIKit
@testable import App8Engine

/// `interactive.follow: "free"` and the shared-element corner morph
/// (transitions.md, Free drag), since 0.7.27.
@MainActor
final class FreeDragTests: XCTestCase {
    private typealias DS = SearchFillsBarTests.BundleDataSource
    private typealias T = DSL.Model.ScreenTransition

    // MARK: - Model

    func testFollowScaleAndSettleSpringDecode() throws {
        let json = #"{ "enabled": true, "follow": "free", "scale": 0.5, "settle": { "duration": 0.4, "spring": { "damping": 0.7 } } }"#
        let c = try JSONDecoder().decode(T.InteractiveConfig.self, from: Data(json.utf8))
        XCTAssertEqual(c.follow, .free)
        XCTAssertEqual(c.scale, 0.5)
        XCTAssertEqual(c.settle?.spring?.damping, 0.7)
        XCTAssertEqual(c.settle?.duration, 0.4)

        let plain = try JSONDecoder().decode(T.InteractiveConfig.self, from: Data(#"{ "follow": "sideways", "scale": 9 }"#.utf8))
        XCTAssertEqual(plain.follow, .edge, "an unknown follow is the edge")
        XCTAssertEqual(plain.scale, 1, "scale is clamped to 0.2…1")
        XCTAssertNil(plain.settle)
        XCTAssertEqual(try JSONDecoder().decode(T.InteractiveConfig.self, from: Data("true".utf8)).follow, .edge)
    }

    // MARK: - Geometry

    func testCardShrinksToTheLimitAndRubberBandsAgainstTheDrag() {
        XCTAssertEqual(FreeDragPopTransition.scale(progress: 0, minScale: 0.6), 1)
        XCTAssertEqual(FreeDragPopTransition.scale(progress: 0.4, minScale: 0.6), 0.8, accuracy: 1e-6)
        XCTAssertEqual(FreeDragPopTransition.scale(progress: 1, minScale: 0.6), 0.6, accuracy: 1e-6)
        XCTAssertEqual(FreeDragPopTransition.scale(progress: 2, minScale: 0.3), 0.3, accuracy: 1e-6)

        let size = CGSize(width: 402, height: 874)
        let toward = FreeDragPopTransition.offset(for: CGPoint(x: 120, y: 0), size: size)
        XCTAssertEqual(toward.x, 120, "1:1 toward the dismissal")
        let back = FreeDragPopTransition.offset(for: CGPoint(x: -120, y: 200), size: size)
        XCTAssertLessThan(back.x, 0)
        XCTAssertGreaterThan(back.x, -120 * 0.56, "the other way is rubber-banded")
        XCTAssertGreaterThan(back.y, 0)
        XCTAssertLessThan(back.y, 200 * 0.56, "vertical is rubber-banded")
    }

    func testDestinationStartsWithTheSourceCorner() {
        let small = CGRect(x: 16, y: 100, width: 120, height: 120)
        let full = CGRect(x: 0, y: 0, width: 402, height: 402)
        // A 20 pt source corner on a 120 pt card, seen through the full-size
        // destination's start transform (scale 120 / 402).
        let start = SharedElementTransitionAnimator.destinationStartCorner(sourceCorner: 20, from: small, to: full)
        XCTAssertEqual(start * 120 / 402, 20, accuracy: 1e-6)
        // The same size both ways: the corner as it is.
        XCTAssertEqual(SharedElementTransitionAnimator.destinationStartCorner(sourceCorner: 20, from: small, to: small), 20)
    }

    // MARK: - App

    private static func box(_ id: String, key: String, corner: Double, size: Double, top: Double) -> [String: Any] {
        ["type": "view", "id": id, "content": [
            "transition": ["key": key],
            "style": ["material": [["id": "\(id)Fill", "type": "fill", "content": ["solid": "#3366CC"]],
                                   ["id": "\(id)Corner", "type": "corner", "content": ["radius": corner]]]],
            "layout": ["top": top, "leading": 16, "width": size, "height": size]
        ] as [String: Any]]
    }

    private static func envelope(follow: String) -> [String: Any] {
        let transition: [String: Any] = [
            "preset": "shared",
            "interactive": ["enabled": true, "follow": follow, "threshold": 0.3, "velocity": 600,
                            "settle": ["duration": 0.2, "spring": ["damping": 1]]]
        ]
        let app: [String: Any] = [
            "title": "Free", "defaultUserInterfaceStyle": "light",
            "navigation": ["startFlow": "f", "flows": [["id": "f", "startScreen": "list"]]],
            "linkHosts": ["example.com"],
            "routes": [["path": "/detail", "push": [["screen": "detail", "transition": transition] as [String: Any]]]]
        ]
        let list: [String: Any] = ["type": "screen", "id": "list", "content": [
            "navigationBar": ["hidden": true],
            "children": [box("card", key: "hero", corner: 20, size: 120, top: 120)]
        ] as [String: Any]]
        let detail: [String: Any] = ["type": "screen", "id": "detail", "content": [
            "navigationBar": ["hidden": true],
            "children": [box("hero", key: "hero", corner: 0, size: 370, top: 80)]
        ] as [String: Any]]
        return ["bundle": ["app": app, "styles": [], "components": [],
                           "screens": ["list": list, "detail": detail] as [String: Any]] as [String: Any]]
    }

    private var window: UIWindow?
    private var instance: App8.Instance?

    override func tearDown() async throws {
        window?.rootViewController = nil
        window = nil
        instance = nil
        try await super.tearDown()
    }

    private func start(follow: String) async throws -> App8.Instance {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.makeKeyAndVisible()
        let instance = App8.instance(dataSource: try DS(envelope: Self.envelope(follow: follow)))
        window.rootViewController = try await instance.startApp()
        window.layoutIfNeeded()
        self.window = window
        self.instance = instance
        try await wait()
        return instance
    }

    private func wait(_ seconds: Double = 1.0) async throws {
        for _ in 0..<Int(seconds * 10) { try await Task.sleep(nanoseconds: 100_000_000) }
    }

    private func find<T>(_ type: T.Type, in vc: UIViewController?) -> T? {
        guard let vc else { return nil }
        if let hit = vc as? T { return hit }
        for child in vc.children { if let hit = find(type, in: child) { return hit } }
        return nil
    }

    private var nav: UINavigationController? { find(UINavigationController.self, in: window?.rootViewController) }
    private var stack: [String] { (nav?.viewControllers ?? []).compactMap { ($0 as? ScreenViewController)?.screenId } }
    private var free: FreeDragPopTransition? { (nav?.delegate as? App8NavTransitionCoordinator)?.freeDrag }

    func testFreeDragFollowsShrinksAndCancelsBack() async throws {
        let instance = try await start(follow: "free")
        XCTAssertTrue(instance.open(link: URL(string: "/detail")!))
        try await wait()
        XCTAssertEqual(stack, ["list", "detail"])
        let drag = try XCTUnwrap(free, "a free drag is installed on the pushed screen")

        drag.start()
        try await wait(0.2)
        drag.follow(translation: CGPoint(x: 100, y: 60), in: CGSize(width: 402, height: 874))
        let state = try XCTUnwrap(drag.cardState)
        let scale = state.transform.a
        XCTAssertEqual(scale, FreeDragPopTransition.scale(progress: 100.0 / 402, minScale: 0.6), accuracy: 1e-6)
        XCTAssertEqual(state.transform.tx, 100, accuracy: 1e-6)
        XCTAssertGreaterThan(state.transform.ty, 0)
        XCTAssertLessThan(state.transform.ty, 60)
        XCTAssertGreaterThan(state.corner, 0, "the card has the display's corners")

        drag.release(finishing: false)
        try await wait()
        XCTAssertEqual(stack, ["list", "detail"], "a short drag springs back")
        let detail = try XCTUnwrap(nav?.topViewController?.view)
        XCTAssertEqual(detail.transform, .identity)
        XCTAssertEqual(detail.alpha, 1)
        XCTAssertNil(nav?.transitionCoordinator)
    }

    func testFreeDragPastTheThresholdPopsAndLeavesNothingBehind() async throws {
        let instance = try await start(follow: "free")
        XCTAssertTrue(instance.open(link: URL(string: "/detail")!))
        try await wait()
        let drag = try XCTUnwrap(free)
        drag.start()
        try await wait(0.2)
        drag.follow(translation: CGPoint(x: 200, y: -40), in: CGSize(width: 402, height: 874))
        drag.release(finishing: true)
        try await wait()
        XCTAssertEqual(stack, ["list"])
        let list = try XCTUnwrap(nav?.topViewController as? ScreenViewController)
        let card = try XCTUnwrap(list.transitionParticipants["hero"]?.view)
        XCTAssertFalse(card.isHidden, "the counterpart is shown again")
        XCTAssertEqual(card.transform, .identity)
        XCTAssertEqual(SharedElementTransitionAnimator.drawnCorner(of: card), 20, accuracy: 0.01, "its own corner is drawn")
        XCTAssertEqual(card.layer.cornerRadius, 0, accuracy: 0.01, "the clip used for the morph is gone")
        XCTAssertEqual(list.view.transform, .identity)
        XCTAssertEqual(list.view.alpha, 1)
        XCTAssertNil(free, "the root screen has no pop")
    }

    func testEdgeFollowKeepsTheEdgeDriver() async throws {
        let instance = try await start(follow: "edge")
        XCTAssertTrue(instance.open(link: URL(string: "/detail")!))
        try await wait()
        XCTAssertEqual(stack, ["list", "detail"])
        XCTAssertNil(free)
    }

    /// A shared pop morphs the real destination's corner: it starts as the
    /// source's (20 on the full-size card, as drawn) and ends as its own.
    func testSharedPushMorphsTheDestinationCorner() async throws {
        let instance = try await start(follow: "edge")
        XCTAssertTrue(instance.open(link: URL(string: "/detail")!))
        // Mid-push: the real destination (corner 0) is clipped with the source's corner.
        try await Task.sleep(nanoseconds: 60_000_000)
        let detail = nav?.viewControllers.last as? ScreenViewController
        let hero = detail?.transitionParticipants["hero"]?.view
        if let hero, nav?.transitionCoordinator != nil {
            XCTAssertTrue(hero.layer.masksToBounds)
            XCTAssertGreaterThan(hero.layer.presentation()?.cornerRadius ?? hero.layer.cornerRadius, 0.5)
        }
        try await wait()
        XCTAssertEqual(hero?.layer.cornerRadius ?? -1, 0, accuracy: 0.01, "its own corner at the end")
        XCTAssertEqual(hero?.layer.masksToBounds, false)
        XCTAssertEqual(hero?.transform, .identity)
    }
}
