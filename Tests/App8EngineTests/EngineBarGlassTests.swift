import XCTest
import UIKit
@testable import App8Engine

/// Engine-drawn tab bars (tab-bar-screen.md, "Bar style"):
/// - `background: "glass"` follows the tab bar screen's `style.glassAppearance`
///   pin: the engine draws the glass and the default label colours in the
///   pinned appearance (also the text bar inside the system platter).
/// - `background: "edgeEffect"` (since 0.7.24): no fill; the selected tab's
///   scroll view draws its bottom scroll-edge effect, automatic style, under
///   the bar's items (iOS 26), with the bar as its edge element.
@MainActor
final class EngineBarGlassTests: XCTestCase {
    typealias DS = SearchFillsBarTests.BundleDataSource

    private var barStyle: [String: Any] = ["variant": "text", "shape": "edge", "height": 49, "background": "glass"]
    private var glassAppearance: String? = "dark"
    private var components: [Any] = []

    nonisolated static func listScreen(_ id: String) -> [String: Any] {
        let rows: [[String: Any]] = (0..<40).map { i in
            ["type": "label", "id": "row\(i)", "content": [
                "properties": ["text": "Item \(i)"],
                "style": ["text": ["fontSize": 17, "color": "#000000"]],
                "layout": ["height": 44]] as [String: Any]]
        }
        return ["type": "screen", "id": id, "content": [
            "navigationBar": ["hidden": true],
            "style": ["backgroundColor": "#FFFFFF"],
            "children": [["type": "scrollView", "id": "list", "content": [
                "properties": ["direction": "vertical"],
                "layout": ["constraints": [
                    ["type": "top", "target": "superview"], ["type": "bottom", "target": "superview"],
                    ["type": "leading", "target": "superview"], ["type": "trailing", "target": "superview"]]],
                "children": [["type": "stackView", "id": "column", "content": [
                    "properties": ["axis": "vertical", "spacing": 0],
                    "layout": ["constraints": [
                        ["type": "top", "target": "superview"], ["type": "bottom", "target": "superview"],
                        ["type": "leading", "target": "superview"], ["type": "trailing", "target": "superview"],
                        ["type": "width", "target": "superview"]]],
                    "children": rows] as [String: Any]]]] as [String: Any]]]] as [String: Any]]
    }

    private func bundle() -> [String: Any] {
        var tabBar: [String: Any] = [
            "tabs": [["id": "home", "label": "Home", "icon": "house", "screen": "home"],
                     ["id": "shop", "label": "Shop", "icon": "bag", "screen": "shop"]],
            "initialTab": "home", "barStyle": barStyle]
        if let glassAppearance { tabBar["style"] = ["glassAppearance": glassAppearance] }
        let screens: [String: Any] = [
            "tabs": ["type": "tabBarScreen", "id": "tabs", "content": tabBar],
            "home": Self.listScreen("home"),
            "shop": Self.listScreen("shop"),
        ]
        return ["bundle": [
            "app": ["title": "T", "navigation": ["startFlow": "f", "flows": [["id": "f", "startScreen": "tabs"]]]],
            "styles": [], "components": components, "screens": screens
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

    private func start() async throws -> (TabBarScreenViewController, StyledTabBarView) {
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.overrideUserInterfaceStyle = .light
        window.makeKeyAndVisible()
        instance = App8.instance(dataSource: try DS(envelope: bundle()))
        window.rootViewController = try await instance.startApp()
        window.layoutIfNeeded()
        for _ in 0..<8 { try await Task.sleep(nanoseconds: 100_000_000) }
        window.layoutIfNeeded()
        let tabs = try XCTUnwrap(all(window).compactMap { $0.next as? TabBarScreenViewController }.first)
        let bar = try XCTUnwrap(all(tabs.view).compactMap { $0 as? StyledTabBarView }.first)
        return (tabs, bar)
    }

    private func labelColor(_ bar: StyledTabBarView, _ id: String) throws -> UIColor {
        let label = try XCTUnwrap(all(bar).compactMap { $0 as? UILabel }.first { $0.text == id })
        return try XCTUnwrap(label.textColor).resolvedColor(with: label.traitCollection)
    }

    private func luminance(_ color: UIColor) -> CGFloat {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return BackdropLuminance.luminance(r: r, g: g, b: b)
    }

    // MARK: - Model

    func testBackgroundKeywords() throws {
        func style(_ background: String) throws -> DSL.Model.TabBarContent.BarStyle {
            let json = #"{"variant":"text","background":"\#(background)"}"#
            return try JSONDecoder().decode(DSL.Model.TabBarContent.BarStyle.self, from: Data(json.utf8))
        }
        let edge = try style("edgeEffect")
        XCTAssertTrue(edge.usesEdgeEffect)
        XCTAssertTrue(edge.isEngineDrawn, "no fill: the engine draws the bar")
        XCTAssertNil(edge.backgroundStyleId, "a keyword, not a style id")
        XCTAssertTrue(edge.followsGlassAppearance)
        XCTAssertNil(try style("glass").backgroundStyleId)
        XCTAssertNil(try style("solid").backgroundStyleId)
        XCTAssertNil(try style("#000000").backgroundStyleId)
        XCTAssertEqual(try style("barFill").backgroundStyleId, "barFill")
        XCTAssertFalse(try style("solid").followsGlassAppearance)
        XCTAssertFalse(try style("#000000").followsGlassAppearance)
        XCTAssertTrue(TabBarScreenViewController.contentIsUnderBar(contentBottom: 900, barTop: 780))
        XCTAssertFalse(TabBarScreenViewController.contentIsUnderBar(contentBottom: 700, barTop: 780))
    }

    // MARK: - Glass pin

    func testEdgeGlassBarPinnedDarkOverLightContent() async throws {
        let (_, bar) = try await start()
        XCTAssertTrue(bar.drawsGlass)
        let glass = try XCTUnwrap(bar.glassView, "the engine draws the edge stripe's glass")
        XCTAssertEqual(glass.glassAppearance, .dark)
        XCTAssertEqual(bar.overrideUserInterfaceStyle, .dark)
        XCTAssertEqual(bar.traitCollection.userInterfaceStyle, .dark, "the app is light; the bar is pinned dark")
        XCTAssertGreaterThan(luminance(try labelColor(bar, "Home")), 0.5, "default labels are light on dark glass")
        let effects = all(glass).compactMap { $0 as? UIVisualEffectView }
        XCTAssertFalse(effects.isEmpty, "a glass / blur effect view")
        XCTAssertTrue(effects.allSatisfy { $0.traitCollection.userInterfaceStyle == .dark || $0.overrideUserInterfaceStyle == .dark })
    }

    func testEdgeGlassBarPinnedLight() async throws {
        glassAppearance = "light"
        let (_, bar) = try await start()
        XCTAssertEqual(bar.glassView?.glassAppearance, .light)
        XCTAssertEqual(bar.traitCollection.userInterfaceStyle, .light)
        XCTAssertLessThan(luminance(try labelColor(bar, "Home")), 0.2, "default labels are dark on light glass")
    }

    func testAutoLeavesTheBarAdaptive() async throws {
        glassAppearance = nil
        let (_, bar) = try await start()
        XCTAssertEqual(bar.overrideUserInterfaceStyle, .unspecified)
        XCTAssertEqual(bar.glassView?.glassAppearance, .auto)
    }

    func testSolidBarIgnoresThePin() async throws {
        barStyle["background"] = "#FFFFFF"
        let (_, bar) = try await start()
        XCTAssertFalse(bar.drawsGlass)
        XCTAssertNil(bar.glassView)
        XCTAssertEqual(bar.overrideUserInterfaceStyle, .unspecified, "an authored background keeps the app's appearance")
    }

    func testTextBarInsideTheSystemPlatterFollowsThePin() async throws {
        barStyle = ["variant": "text", "background": "glass"]
        let (tabs, bar) = try await start()
        XCTAssertFalse(tabs.tabBar.isHidden, "a floating glass bar is the system bar")
        XCTAssertTrue(bar.isDescendant(of: tabs.tabBar))
        XCTAssertNil(bar.glassView, "the platter draws the glass")
        XCTAssertEqual(tabs.tabBar.overrideUserInterfaceStyle, .dark)
        XCTAssertEqual(bar.traitCollection.userInterfaceStyle, .dark)
        XCTAssertGreaterThan(luminance(try labelColor(bar, "Home")), 0.5)
    }

    // MARK: - Edge effect background

    func testEdgeEffectBarHasNoFillAndAttachesTheScrollEdge() async throws {
        barStyle = ["variant": "text", "shape": "edge", "height": 49, "background": "edgeEffect"]
        glassAppearance = nil
        let (tabs, bar) = try await start()
        XCTAssertTrue(tabs.tabBar.isHidden, "engine-drawn")
        XCTAssertTrue(bar.usesEdgeEffect)
        XCTAssertNil(bar.glassView, "no glass")
        // Full-width views behind the items (the selection capsule is not one).
        let backgrounds = all(bar).filter { $0 !== bar && $0.bounds.width >= bar.bounds.width - 0.5 && !$0.isHidden && $0.alpha > 0 }
        // (Before iOS 26 the chrome material fades in while content is under the bar.)
        let filled = backgrounds.filter { ($0.backgroundColor?.cgColor.alpha ?? 0) > 0 || ($0 is UIVisualEffectView && $0.window?.windowScene != nil && ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26) }
        XCTAssertTrue(filled.isEmpty, "no fill behind the items: \(filled)")
        if #available(iOS 26.0, *) {
            let interaction = try XCTUnwrap(tabs.barEdgeEffectInteraction as? UIScrollEdgeElementContainerInteraction)
            XCTAssertEqual(interaction.edge, .bottom)
            let home = try XCTUnwrap(all(window).compactMap { $0.next as? ScreenViewController }.first { $0.view.window != nil && $0.tabBarController === tabs })
            let scroll = try XCTUnwrap(ScreenViewController.firstVerticalScrollView(in: home.view))
            XCTAssertTrue(interaction.scrollView === scroll, "the selected tab's list")
            XCTAssertEqual(scroll.bottomEdgeEffect.style, .automatic)
            XCTAssertFalse(scroll.bottomEdgeEffect.isHidden)
        } else {
            XCTAssertTrue(bar.hasContentUnder, "the 40-row list reaches under the bar")
        }
    }

    func testEdgeEffectFollowsTheSelectedTab() async throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("iOS 26 scroll-edge effect") }
        barStyle = ["variant": "text", "background": "edgeEffect"]
        let (tabs, _) = try await start()
        tabs.selectedIndex = 1
        for _ in 0..<15 { try await Task.sleep(nanoseconds: 100_000_000) }
        window.layoutIfNeeded()
        let interaction = try XCTUnwrap(tabs.barEdgeEffectInteraction as? UIScrollEdgeElementContainerInteraction)
        let nav = try XCTUnwrap(tabs.selectedViewController as? UINavigationController)
        let shop = try XCTUnwrap(nav.topViewController as? ScreenViewController)
        XCTAssertTrue(interaction.scrollView === ScreenViewController.firstVerticalScrollView(in: shop.view))
    }

    func testComponentBarWithEdgeEffect() async throws {
        components = [["type": "view", "id": "customBar", "content": [
            "children": [["type": "label", "id": "customBarLabel", "content": [
                "properties": ["text": "{{selectedTab}}"],
                "layout": ["constraints": [["type": "centerX", "target": "superview"], ["type": "centerY", "target": "superview"]]]
            ] as [String: Any]]]] as [String: Any]]]
        barStyle = ["component": "customBar", "shape": "edge", "height": 56, "background": "edgeEffect"]
        let (tabs, bar) = try await start()
        XCTAssertTrue(tabs.tabBar.isHidden)
        XCTAssertTrue(bar.usesEdgeEffect)
        XCTAssertEqual(bar.overrideUserInterfaceStyle, .dark, "the pin reaches the template's default colours")
        if #available(iOS 26.0, *) {
            XCTAssertNotNil(tabs.barEdgeEffectInteraction)
        }
    }
}
