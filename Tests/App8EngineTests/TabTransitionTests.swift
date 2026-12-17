//
//  TabTransitionTests.swift
//  App8EngineTests
//
//  navigation.md, "Transitions": a push inside a tab takes the same transition as
//  in a flow (the action's, else the target screen's, else the app's default),
//  and its pop runs it back, with the interactive pop. Up to 0.7.26 a tab ran
//  only the zoom and `none`; every other transition was UIKit's push.
//

import XCTest
@testable import App8Engine

@MainActor
final class TabTransitionTests: XCTestCase {
    private typealias DS = SearchFillsBarTests.BundleDataSource

    private static let slide: [String: Any] = ["preset": "slide", "interactive": ["enabled": true, "threshold": 0.5, "velocity": 200]]

    private static func screen(_ id: String, transition: [String: Any]? = nil, hidesTabBar: Bool = false) -> [String: Any] {
        var content: [String: Any] = ["navigationBar": ["title": id], "children": [] as [Any]]
        if let transition { content["transition"] = transition }
        if hidesTabBar { content["hidesTabBar"] = true }
        return ["type": "screen", "id": id, "content": content]
    }

    private static func envelope(appDefault: [String: Any]?) -> [String: Any] {
        var app: [String: Any] = [
            "title": "Tabs", "defaultUserInterfaceStyle": "light",
            "navigation": ["startFlow": "f", "flows": [["id": "f", "startScreen": "tabs"]]]
        ]
        if let appDefault { app["defaultTransition"] = appDefault }
        let tabs: [String: Any] = ["type": "tabBarScreen", "id": "tabs", "content": ["initialTab": "one", "tabs": [
            ["id": "one", "label": "One", "icon": "circle", "screen": "home"],
            ["id": "two", "label": "Two", "icon": "square", "screen": "other"]
        ]]]
        return ["bundle": [
            "app": app, "styles": [], "components": [],
            "screens": [
                "tabs": tabs, "home": screen("home"), "other": screen("other"),
                "plain": screen("plain"),
                "own": screen("own", transition: slide, hidesTabBar: true)
            ] as [String: Any]
        ] as [String: Any]]
    }

    private var window: UIWindow?
    private var instance: App8.Instance?

    override func tearDown() async throws {
        window?.rootViewController = nil
        window = nil
        instance = nil
        try await super.tearDown()
    }

    private func start(appDefault: [String: Any]? = nil) async throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.makeKeyAndVisible()
        let instance = App8.instance(dataSource: try DS(envelope: Self.envelope(appDefault: appDefault)))
        window.rootViewController = try await instance.startApp()
        window.layoutIfNeeded()
        self.window = window
        self.instance = instance
        try await wait()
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

    private var tabBar: TabBarScreenViewController? { find(TabBarScreenViewController.self, in: window?.rootViewController) }
    private var nav: UINavigationController? { tabBar?.selectedNavigationController }
    private var stack: [String] { (nav?.viewControllers ?? []).compactMap { ($0 as? ScreenViewController)?.screenId } }
    /// Whether the top screen's pop is the engine's (a registered custom or shared transition).
    private var topHasOwnPop: Bool {
        guard let tabBar, let nav else { return false }
        return tabBar.transitionCoordinator(for: nav).wantsCustomTransitions
    }

    private func push(_ id: String, transition: [String: Any]? = nil) throws {
        let resolved = try transition.map { raw -> DSL.Model.ScreenTransition.Resolved in
            let inline = try JSONDecoder().decode(DSL.Model.ScreenTransition.Inline.self, from: JSONSerialization.data(withJSONObject: raw))
            return try XCTUnwrap(DSL.Model.ScreenTransition.resolve(inline))
        }
        NotificationCenter.default.post(name: .app8NavigationRequest, object: NavigationRequest(type: .push(screenId: id, params: [:]), transition: resolved))
    }

    private func pop() {
        NotificationCenter.default.post(name: .app8NavigationRequest, object: NavigationRequest(type: .pop))
    }

    func testAnActionTransitionRunsInATabAndItsPopIsTheEngines() async throws {
        try await start()
        try push("plain", transition: Self.slide)
        try await wait()
        XCTAssertEqual(stack, ["home", "plain"])
        XCTAssertTrue(topHasOwnPop, "the slide is registered on the tab's stack")
        XCTAssertEqual(nav?.interactivePopGestureRecognizer?.isEnabled, false, "the engine's edge pan drives the pop")
        pop()
        try await wait()
        XCTAssertEqual(stack, ["home"])
        XCTAssertFalse(topHasOwnPop)
    }

    func testTheTargetScreensTransitionRunsInATab() async throws {
        try await start()
        try push("own")
        try await wait()
        XCTAssertEqual(stack, ["home", "own"])
        XCTAssertTrue(topHasOwnPop)
        XCTAssertTrue(tabBar?.tabBar.isHidden ?? false || (tabBar?.tabBar.frame.minY ?? 0) >= 844, "hidesTabBar")
        pop()
        try await wait()
        XCTAssertEqual(stack, ["home"])
        XCTAssertFalse(tabBar?.tabBar.isHidden ?? true)
        XCTAssertEqual(tabBar?.tabBar.transform, .identity)
    }

    func testTheAppDefaultRunsInATab() async throws {
        try await start(appDefault: Self.slide)
        try push("plain")
        try await wait()
        XCTAssertEqual(stack, ["home", "plain"])
        XCTAssertTrue(topHasOwnPop)
    }

    func testNoTransitionKeepsUIKitsPushAndSwipe() async throws {
        try await start()
        try push("plain")
        try await wait()
        XCTAssertEqual(stack, ["home", "plain"])
        XCTAssertFalse(topHasOwnPop)
        XCTAssertEqual(nav?.interactivePopGestureRecognizer?.isEnabled, true)
    }

    func testOverlappingPushesStillQueue() async throws {
        try await start()
        try push("own")
        try push("plain", transition: Self.slide)
        try await wait(1.5)
        XCTAssertEqual(stack, ["home", "own", "plain"])
        XCTAssertTrue(topHasOwnPop)
    }
}
