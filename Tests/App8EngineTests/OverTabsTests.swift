import XCTest
import UIKit
@testable import App8Engine

/// `over: "tabs"` (navigation.md, Push above the tab bar): a push on the
/// flow's stack, over the tab bar screen; back returns to the tab bar with its
/// tab and the tab's stack unchanged.
@MainActor
final class OverTabsTests: XCTestCase {
    typealias DS = SearchFillsBarTests.BundleDataSource

    private func bundle() -> [String: Any] {
        func screen(_ id: String) -> [String: Any] {
            ["type": "screen", "id": id, "content": ["navigationBar": ["title": id], "children": [] as [Any]] as [String: Any]]
        }
        let screens: [String: Any] = [
            "tabs": ["type": "tabBarScreen", "id": "tabs", "content": [
                "tabs": [["id": "one", "label": "One", "icon": "house", "screen": "one"],
                         ["id": "two", "label": "Two", "icon": "bag", "screen": "two"]],
                "initialTab": "one"] as [String: Any]],
            "one": screen("one"), "two": screen("two"), "inner": screen("inner"), "cover": screen("cover"), "next": screen("next")
        ]
        return ["bundle": [
            "app": ["title": "T", "navigation": ["startFlow": "f", "flows": [["id": "f", "startScreen": "tabs"]]]],
            "styles": [], "components": [], "screens": screens
        ] as [String: Any]]
    }

    private var window: UIWindow!
    private var instance: App8.Instance!

    override func tearDown() async throws {
        window?.rootViewController = nil
        window = nil
        instance = nil
    }

    private func all(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(all) }

    private func start() async throws -> UITabBarController {
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.makeKeyAndVisible()
        instance = App8.instance(dataSource: try DS(envelope: bundle()))
        window.rootViewController = try await instance.startApp()
        window.layoutIfNeeded()
        for _ in 0..<8 { try await Task.sleep(nanoseconds: 100_000_000) }
        let screen = try XCTUnwrap(all(window).compactMap { $0.next as? ScreenViewController }.first)
        return try XCTUnwrap(screen.tabBarController)
    }

    private func post(_ request: NavigationRequest) async throws {
        NotificationCenter.default.post(name: .app8NavigationRequest, object: request)
        for _ in 0..<12 { try await Task.sleep(nanoseconds: 100_000_000) }
        window.layoutIfNeeded()
    }

    private func ids(_ nav: UINavigationController?) -> [String] {
        (nav?.viewControllers ?? []).map { ($0 as? ScreenViewController)?.screenId ?? "\(type(of: $0))" }
    }

    func testPushOverTabsCoversTheTabBarAndBackRestoresIt() async throws {
        let tabs = try await start()
        let tab = try XCTUnwrap(tabs.selectedViewController as? UINavigationController)
        var inner = NavigationRequest(type: .push(screenId: "inner", params: [:]))
        inner.overTabs = false
        try await post(inner)
        XCTAssertEqual(ids(tab), ["one", "inner"], "a plain push stays on the tab's stack")
        XCTAssertNil(tabs.navigationController, "no flow stack until a push over the tabs")

        var cover = NavigationRequest(type: .push(screenId: "cover", params: [:]))
        cover.overTabs = true
        try await post(cover)
        let flow = try XCTUnwrap(tabs.navigationController, "the tab bar screen sits on the flow's stack")
        XCTAssertEqual(flow.viewControllers.count, 2)
        XCTAssertTrue(flow.viewControllers.first === tabs)
        XCTAssertEqual((flow.topViewController as? ScreenViewController)?.screenId, "cover")
        XCTAssertEqual(ids(tab), ["one", "inner"], "the tab's stack is unchanged")

        // A plain push from the covering screen goes on the flow's stack too.
        try await post(NavigationRequest(type: .push(screenId: "next", params: [:])))
        XCTAssertEqual(flow.viewControllers.count, 3)
        XCTAssertEqual(ids(tab), ["one", "inner"])

        try await post(NavigationRequest(type: .popToRoot))
        XCTAssertTrue(flow.topViewController === tabs, "back to the tab bar screen")
        XCTAssertEqual(ids(tab), ["one", "inner"], "its tab's stack as it was")
        XCTAssertEqual(tabs.selectedIndex, 0)

        // The tab bar on top again: pushes and pops are the tab's.
        try await post(NavigationRequest(type: .pop))
        XCTAssertEqual(ids(tab), ["one"])
        XCTAssertEqual(flow.viewControllers.count, 1)
    }

    /// A route: entries from the first `over: "tabs"` on go on the flow's
    /// stack; a later route without one uncovers the tab bar.
    func testRoutePushOverTabs() async throws {
        let tabs = try await start()
        let tab = try XCTUnwrap(tabs.selectedViewController as? UINavigationController)
        let flowVC = try XCTUnwrap(all(window).compactMap { $0.next as? FlowViewController }.first)
        var plan = RoutePlan()
        plan.pushes = [RoutePlan.Screen(screenId: "inner", params: [:], transition: nil),
                       RoutePlan.Screen(screenId: "cover", params: [:], transition: nil, overTabs: true)]
        try await flowVC.applyRoute(plan, animated: false)
        window.layoutIfNeeded()
        XCTAssertEqual(ids(tab), ["one", "inner"])
        XCTAssertEqual(ids(tabs.navigationController).last, "cover")
        XCTAssertTrue(flowVC.coversTabBar)
        XCTAssertEqual(flowVC.topScreenViewController?.screenId, "cover")

        var back = RoutePlan()
        back.tab = "two"
        try await flowVC.applyRoute(back, animated: false)
        window.layoutIfNeeded()
        XCTAssertFalse(flowVC.coversTabBar, "a route uncovers the tab bar")
        XCTAssertEqual(tabs.selectedIndex, 1)
    }
}
