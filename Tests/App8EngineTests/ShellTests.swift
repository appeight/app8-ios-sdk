import XCTest
import UIKit
import UIKit.UIGestureRecognizerSubclass
@testable import App8Engine

/// Shell features of 0.7.27: tab bar numbers that follow the screen, glass tint,
/// `selectTab` reselect, hidden tabs, the tab content transition, pan actions,
/// `screen.sensorHousing`, the app overlay and anchored popups.
@MainActor
final class ShellTests: XCTestCase {
    typealias DS = SearchFillsBarTests.BundleDataSource

    private var window: UIWindow!
    private var instance: App8.Instance!

    override func tearDown() async throws {
        window?.rootViewController = nil
        window = nil
        instance = nil
    }

    private func all(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(all) }

    private static func screen(_ id: String, children: [Any] = [], extra: [String: Any] = [:]) -> [String: Any] {
        var content: [String: Any] = ["navigationBar": ["title": id], "children": children]
        content.merge(extra) { $1 }
        return ["type": "screen", "id": id, "content": content]
    }

    private static func label(_ id: String, _ text: String, top: Double = 120) -> [String: Any] {
        ["type": "label", "id": id, "content": ["properties": ["text": text], "layout": ["top": top, "leading": 16]] as [String: Any]]
    }

    /// An app whose start screen is a tab bar screen with `tabs` content.
    private static func envelope(tabs: [String: Any], screens: [String: Any] = [:], app: [String: Any] = [:],
                                 components: [Any] = [], styles: [Any] = []) -> [String: Any] {
        var appJSON: [String: Any] = ["title": "Shell", "defaultUserInterfaceStyle": "light",
                                      "navigation": ["startFlow": "f", "flows": [["id": "f", "startScreen": "tabs"]]]]
        appJSON.merge(app) { $1 }
        var all: [String: Any] = ["tabs": ["type": "tabBarScreen", "id": "tabs", "content": tabs]]
        for id in ["one", "two", "three"] { all[id] = screen(id, children: [label("\(id)Label", "Screen \(id)")]) }
        all.merge(screens) { $1 }
        // `styles` is one styles file: a list of style entities.
        return ["bundle": ["app": appJSON, "styles": [styles], "components": components, "screens": all] as [String: Any]]
    }

    private static let threeTabs: [[String: Any]] = [
        ["id": "one", "label": "One", "icon": "circle", "screen": "one"],
        ["id": "two", "label": "Two", "icon": "square", "screen": "two"],
        ["id": "three", "label": "Three", "icon": "triangle", "screen": "three"],
    ]

    @discardableResult
    private func start(_ envelope: [String: Any]) async throws -> TabBarScreenViewController {
        // A window in a scene when the test host has one: UIKit then runs tab changes and presentations.
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        } else {
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        }
        window.makeKeyAndVisible()
        instance = App8.instance(dataSource: try DS(envelope: envelope))
        window.rootViewController = try await instance.startApp()
        window.layoutIfNeeded()
        try await wait(0.8)
        return try XCTUnwrap(tabBar)
    }

    private func wait(_ seconds: Double = 0.5) async throws {
        for _ in 0..<Int(seconds * 20) { try await Task.sleep(nanoseconds: 50_000_000) }
        window?.layoutIfNeeded()
    }

    private func find<T>(_ type: T.Type, in vc: UIViewController?) -> T? {
        guard let vc else { return nil }
        if let hit = vc as? T { return hit }
        for child in vc.children { if let hit = find(type, in: child) { return hit } }
        if let presented = vc.presentedViewController, presented !== vc { return find(type, in: presented) }
        return nil
    }

    private var tabBar: TabBarScreenViewController? { find(TabBarScreenViewController.self, in: window?.rootViewController) }

    // MARK: - 9. Bar numbers that follow the screen

    func testBarStyleNumbersFollowTheScreen() async throws {
        let tabs = try await start(Self.envelope(tabs: [
            "tabs": Self.threeTabs,
            "barStyle": ["variant": "text", "shape": "floating", "background": "#000000",
                         "height": "{{screen.height > 800 ? 40 : 30}}",
                         "bottomOffset": "{{screen.height > 800 ? 4 : 0}}",
                         "sideInset": "{{screen.width > 380 ? 30 : 10}}"] as [String: Any],
        ]))
        let bar = try XCTUnwrap(all(tabs.view).compactMap { $0 as? StyledTabBarView }.first)
        let frame = bar.convert(bar.bounds, to: tabs.view)
        XCTAssertEqual(frame.height, 40)
        XCTAssertEqual(frame.minX, 30)
        XCTAssertEqual(tabs.view.bounds.maxY - frame.maxY, tabs.view.safeAreaInsets.bottom + 4, accuracy: 0.5)
    }

    func testShadowOfABarBackgroundMaterialIsNotCutOff() async throws {
        let material: [String: Any] = ["id": "barMaterial", "type": "material", "content": [
            ["id": "barFill", "type": "fill", "content": ["solid": "#FFFFFF"]],
            ["id": "barShadow", "type": "shadow", "content": [["color": "#000000", "radius": 12, "offset": ["x": 0, "y": 4], "opacity": 0.3]]],
        ]]
        let tabs = try await start(Self.envelope(tabs: [
            "tabs": Self.threeTabs,
            "barStyle": ["variant": "text", "shape": "floating", "background": "barMaterial", "height": 56, "cornerRadius": 12] as [String: Any],
        ], styles: [material]))
        let bar = try XCTUnwrap(all(tabs.view).compactMap { $0 as? StyledTabBarView }.first)
        func layers(_ l: CALayer) -> [CALayer] { [l] + (l.sublayers ?? []).flatMap(layers) }
        guard let shadow = layers(bar.layer).first(where: { $0.shadowOpacity > 0 }) else {
            func tree(_ v: UIView, _ d: Int = 0) -> String {
                String(repeating: " ", count: d) + "\(type(of: v)) \(v.frame) clips=\(v.clipsToBounds) layers=\((v.layer.sublayers ?? []).map { "\(type(of: $0))" })\n" + v.subviews.map { tree($0, d + 1) }.joined()
            }
            return XCTFail("no shadow; styleId=\(bar.backgroundStyleId ?? "nil")\n" + tree(bar))
        }
        var layer: CALayer? = shadow.superlayer
        while let l = layer, l !== bar.layer.superlayer {
            XCTAssertFalse(l.masksToBounds, "\(l) clips the shadow")
            layer = l.superlayer
        }
        XCTAssertNotNil(shadow.shadowPath, "the shadow follows the bar's corner")
    }

    // MARK: - 1. Glass tint

    private func material(_ json: String) throws -> DSL.Model.Style.Material {
        try JSONDecoder().decode(DSL.Model.Style.Material.self, from: Data(json.utf8))
    }

    func testGlassTintIsTheGlassEffectsTint() throws {
        let view = MaterialView(frame: CGRect(x: 0, y: 0, width: 350, height: 64))
        view.update(material: try material(##"[{ "id": "g", "type": "visualEffect", "content": { "glass": "clear", "tint": "#3366CC66" } }, { "id": "c", "type": "corner", "content": { "radius": "capsule" } }]"##))
        let effect = try XCTUnwrap(all(view).compactMap { $0 as? UIVisualEffectView }.first)
        func rgba(_ c: UIColor?) -> [Int] {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            c?.getRed(&r, green: &g, blue: &b, alpha: &a)
            return [r, g, b, a].map { Int(($0 * 255).rounded()) }
        }
        let expected = [0x33, 0x66, 0xCC, 0x66]
        if #available(iOS 26.0, *) {
            let glass = try XCTUnwrap(effect.effect as? UIGlassEffect)
            XCTAssertEqual(rgba(glass.tintColor), expected)
        } else {
            XCTAssertEqual(rgba(effect.contentView.viewWithTag(MaterialView.tintViewTag)?.backgroundColor), expected)
        }
        // A new tint is applied to the same glass; none takes it away.
        view.update(material: try material(##"[{ "id": "g", "type": "visualEffect", "content": { "glass": "clear" } }]"##))
        let same = try XCTUnwrap(all(view).compactMap { $0 as? UIVisualEffectView }.first)
        XCTAssertTrue(same === effect)
        if #available(iOS 26.0, *) {
            XCTAssertNil((same.effect as? UIGlassEffect)?.tintColor)
        } else {
            XCTAssertNil(same.contentView.viewWithTag(MaterialView.tintViewTag))
        }
        // A mistyped tint is ignored; the glass stays.
        view.update(material: try material(##"[{ "id": "g", "type": "visualEffect", "content": { "glass": "normal", "tint": 5 } }]"##))
        XCTAssertNotNil(all(view).compactMap { $0 as? UIVisualEffectView }.first)
    }

    func testGlassTintWithContainerAndPin() throws {
        let view = MaterialView(frame: CGRect(x: 0, y: 0, width: 200, height: 50))
        view.update(material: try material(##"[{ "id": "g", "type": "visualEffect", "content": { "glass": "normal", "container": true, "tint": "#FF000033" } }]"##))
        view.glassAppearance = .dark
        let effect = try XCTUnwrap(all(view).compactMap { $0 as? UIVisualEffectView }.first)
        if #available(iOS 26.0, *) {
            let glass = try XCTUnwrap(effect.effect as? UIGlassEffect)
            XCTAssertTrue(glass.isInteractive, "container glass stays interactive")
            XCTAssertEqual(glass.tintColor?.cgColor.alpha ?? 0, 0x33 / 255, accuracy: 0.01, "the tint wins over the pin")
        }
    }

    // MARK: - 8. Reselect

    private func post(_ type: NavigationRequestType, reselect: Bool = false) {
        var request = NavigationRequest(type: type)
        request.reselect = reselect
        NotificationCenter.default.post(name: .app8NavigationRequest, object: request)
    }

    func testSelectTabReselectPopsToTheRoot() async throws {
        let tabs = try await start(Self.envelope(tabs: ["tabs": Self.threeTabs]))
        post(.push(screenId: "two", params: [:]))
        try await wait(0.8)
        XCTAssertEqual(tabs.selectedNavigationController?.viewControllers.count, 2)
        post(.selectTab(index: nil, id: "one"))
        try await wait(0.6)
        XCTAssertEqual(tabs.selectedNavigationController?.viewControllers.count, 2, "without reselect nothing happens")
        post(.selectTab(index: nil, id: "one"), reselect: true)
        try await wait(0.8)
        XCTAssertEqual(tabs.selectedNavigationController?.viewControllers.count, 1, "reselect pops to the root")
        // On another tab, reselect is an ordinary selection.
        post(.selectTab(index: nil, id: "three"), reselect: true)
        try await wait(0.5)
        XCTAssertEqual(tabs.selectedIndex, 2)
    }

    func testSelectTabActionDecodesReselect() throws {
        let action = try JSONDecoder().decode(DSL.Model.Action.self, from: Data(#"{ "type": "selectTab", "tabId": "a", "reselect": true }"#.utf8))
        XCTAssertEqual(action.reselect, true)
        let plain = try JSONDecoder().decode(DSL.Model.Action.self, from: Data(#"{ "type": "selectTab", "tabId": "a" }"#.utf8))
        XCTAssertNil(plain.reselect)
    }

    // MARK: - 4. Hidden tabs

    func testHiddenTabsAreLeftOutLiveAndCannotBeSelected() async throws {
        var tabsList = Self.threeTabs
        tabsList[1]["isHidden"] = "{{!showTwo}}"
        tabsList[2]["isHidden"] = false
        let tabs = try await start(Self.envelope(tabs: ["tabs": tabsList],
                                                 app: ["variables": ["showTwo": ["type": "boolean", "initialValue": false]]]))
        XCTAssertEqual(tabs.viewControllers?.count, 2)
        XCTAssertEqual(tabs.tabBar.items?.map(\.title), ["One", "Three"])
        XCTAssertFalse(tabs.hasTab("two"), "a route to a hidden tab does not match")
        post(.selectTab(index: nil, id: "two"))
        try await wait(0.3)
        XCTAssertEqual(tabs.selectedIndex, 0, "selectTab to a hidden tab does nothing")
        post(.selectTab(index: 1, id: nil))
        try await wait(0.3)
        XCTAssertEqual(tabs.tabBar.selectedItem?.title, "Three", "tabIndex counts the tabs shown")

        let store = try XCTUnwrap((instance as? A8)?.appService?.appVariableStore)
        try store.setValue(name: "showTwo", value: true)
        try await wait(0.3)
        XCTAssertEqual(tabs.tabBar.items?.map(\.title), ["One", "Two", "Three"])
        XCTAssertEqual(tabs.tabBar.selectedItem?.title, "Three", "the selected tab stays selected")
        post(.selectTab(index: nil, id: "two"))
        try await wait(0.3)
        try store.setValue(name: "showTwo", value: false)
        try await wait(0.3)
        XCTAssertEqual(tabs.tabBar.selectedItem?.title, "One", "hiding the selected tab selects the first one shown")
    }

    func testHiddenTabsInATextBar() async throws {
        var tabsList = Self.threeTabs
        tabsList[0]["isHidden"] = "{{hideOne}}"
        let tabs = try await start(Self.envelope(tabs: ["tabs": tabsList, "initialTab": "two",
                                                        "barStyle": ["variant": "text", "shape": "floating", "background": "#000000"]],
                                                 app: ["variables": ["hideOne": ["type": "boolean", "initialValue": true]]]))
        let bar = try XCTUnwrap(all(tabs.view).compactMap { $0 as? StyledTabBarView }.first)
        func labels() -> [String] { all(bar).compactMap { ($0 as? UILabel)?.text }.filter { ["One", "Two", "Three"].contains($0) } }
        XCTAssertEqual(Set(labels()), ["Two", "Three"])
        XCTAssertEqual(bar.selectedIndex, 0)
        let store = try XCTUnwrap((instance as? A8)?.appService?.appVariableStore)
        try store.setValue(name: "hideOne", value: false)
        try await wait(0.4)
        XCTAssertEqual(Set(labels()), ["One", "Two", "Three"])
        XCTAssertEqual(bar.selectedIndex, 1, "Two stays selected, now second")
    }

    // MARK: - 3. Tab transition

    func testTabFadeShowsTheNewTabAtOnceAndFadesTheOldOneOut() async throws {
        let tabs = try await start(Self.envelope(tabs: ["tabs": Self.threeTabs,
                                                        "tabTransition": ["type": "fade", "animation": ["duration": 0.4, "curve": "linear"]]]))
        try await wait(2.5) // every tab built (prewarm)
        func chain(_ v: UIView?) -> String {
            var out: [String] = []
            var c = v
            while let x = c { out.append("\(type(of: x))"); c = x.superview }
            return out.joined(separator: " < ")
        }
        tabs.selectedIndex = 1
        XCTAssertEqual(tabs.tabFadeViews.count, 1, "the old tab fades out over the new one: \(tabs.tabFadeSkipped)")
        try await Task.sleep(nanoseconds: 50_000_000)
        let shown = tabs.selectedViewController
        let fade = try XCTUnwrap(tabs.tabFadeViews.first)
        XCTAssertTrue(fade.superview === tabs.view)
        if let bar = tabs.view.subviews.firstIndex(of: tabs.tabBar), let index = tabs.view.subviews.firstIndex(of: fade) {
            XCTAssertLessThan(index, bar, "under the bar")
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        // UIKit puts the new tab in the window only in a test host with a window scene.
        guard shown?.view.window != nil else {
            try await wait(0.8)
            XCTAssertTrue(tabs.tabFadeViews.isEmpty)
            return
        }
        tabs.selectedIndex = 2
        XCTAssertEqual(tabs.tabFadeViews.count, 2, "a second change during the fade: \(tabs.tabFadeSkipped) \(chain(shown?.view))")
        if tabs.tabFadeViews.count == 2, let a = tabs.view.subviews.firstIndex(of: tabs.tabFadeViews[1]), let b = tabs.view.subviews.firstIndex(of: fade) {
            XCTAssertLessThan(a, b, "the new snapshot goes under the earlier one, so what is on screen does not jump")
        }
        try await wait(0.8)
        XCTAssertTrue(tabs.tabFadeViews.isEmpty)
    }

    func testTabChangeIsInstantWithoutTransition() async throws {
        let tabs = try await start(Self.envelope(tabs: ["tabs": Self.threeTabs]))
        tabs.selectedIndex = 1
        XCTAssertTrue(tabs.tabFadeViews.isEmpty)
        let lenient = try JSONDecoder().decode(DSL.Model.TabBarContent.TabTransition.self, from: Data(#"{ "type": "spin", "animation": 3 }"#.utf8))
        XCTAssertEqual(lenient.type, .none)
        XCTAssertNil(lenient.animation)
    }

    // MARK: 9. Back swipe from a few points off the edge

    /// A pan whose numbers the test sets.
    private final class FakePan: UIPanGestureRecognizer {
        var start = CGPoint.zero, moved = CGPoint.zero, speed = CGPoint.zero
        override func location(in view: UIView?) -> CGPoint { CGPoint(x: start.x + moved.x, y: start.y + moved.y) }
        override func translation(in view: UIView?) -> CGPoint { moved }
        override func velocity(in view: UIView?) -> CGPoint { speed }
    }

    func testBackSwipeEdgeClaimsADragFromAFewPointsOffTheEdgeOnAScreenThatCanGoBack() async throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        let root = UIViewController(), pushed = UIViewController()
        let nav = UINavigationController(rootViewController: root)
        window.rootViewController = nav
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        nav.pushViewController(pushed, animated: false)
        window.layoutIfNeeded()
        let content = UIView(frame: pushed.view.bounds)
        pushed.view.addSubview(content)
        let pan = FakePan()
        func claims(_ x: CGFloat, _ vx: CGFloat, _ vy: CGFloat = 0, in view: UIView? = nil) -> Bool {
            pan.start = CGPoint(x: x, y: 400); pan.moved = CGPoint(x: 6, y: 0); pan.speed = CGPoint(x: vx, y: vy)
            return BackSwipeEdge.claims(pan, in: view ?? content)
        }
        XCTAssertTrue(claims(3.9, 300), "3.9 pt from the edge, toward the trailing side")
        XCTAssertTrue(claims(19, 300))
        XCTAssertFalse(claims(21, 300), "outside the zone the content keeps the drag")
        XCTAssertFalse(claims(3.9, -300), "toward the edge")
        XCTAssertFalse(claims(3.9, 100, 300), "mostly vertical")
        let rootContent = UIView(frame: root.view.bounds)
        root.view.addSubview(rootContent)
        nav.popViewController(animated: false)
        window.layoutIfNeeded()
        XCTAssertFalse(claims(3.9, 300, in: rootContent), "a root screen cannot go back")
    }

    // MARK: - 2. Pan actions

    private func cview(_ id: String, in root: UIView) -> CView? {
        all(root).compactMap { $0 as? CView }.first { $0.accessibilityIdentifier == id }
    }

    func testPanActionsRunWithPanInScope() async throws {
        let strip: [String: Any] = ["type": "view", "id": "strip", "content": [
            "layout": ["top": 200, "leading": 0, "width": 300, "height": 50],
            "style": ["backgroundColor": "#DDDDDD"],
            "gestures": ["pan": [
                "onBegan": [["type": "updateVariable", "variable": "began", "value": "{{pan.x}}"]],
                "onChanged": [["type": "updateVariable", "variable": "picked", "value": "{{floor(pan.x / (view.width / 3))}}"],
                              ["type": "updateVariable", "variable": "moved", "value": "{{pan.translation.x}}"]],
                "onEnded": [["type": "updateVariable", "variable": "flung", "value": "{{pan.velocity.x}}"]],
            ] as [String: Any]],
        ] as [String: Any]]
        let tabs = try await start(Self.envelope(tabs: ["tabs": Self.threeTabs], screens: [
            "one": Self.screen("one", children: [strip]),
        ], app: ["variables": ["began": ["type": "number", "initialValue": -1], "picked": ["type": "number", "initialValue": -1],
                               "moved": ["type": "number", "initialValue": 0], "flung": ["type": "number", "initialValue": 0]]]))
        let view = try XCTUnwrap(all(tabs.view).compactMap { $0 as? CView }.first { $0.bounds.width == 300 && $0.bounds.height == 50 })
        func send(_ state: UIGestureRecognizer.State, x: CGFloat, vx: CGFloat = 0) {
            view.handlePan(state, translation: CGPoint(x: x - 10, y: 0), velocity: CGPoint(x: vx, y: 0), location: CGPoint(x: x, y: 25))
        }
        let store = try XCTUnwrap((instance as? A8)?.appService?.appVariableStore)
        func value(_ name: String) -> Double? { (store.getValue(name: name) as? NSNumber)?.doubleValue }
        send(.began, x: 22)
        XCTAssertEqual(value("began"), 22)
        send(.changed, x: 160)
        XCTAssertEqual(value("picked"), 1, "the middle third")
        XCTAssertEqual(value("moved"), 150)
        send(.changed, x: 290)
        XCTAssertEqual(value("picked"), 2)
        send(.ended, x: 290, vx: 420)
        XCTAssertEqual(value("flung"), 420)
    }

    func testPanActionsDecodeLeniently() throws {
        let pan = try JSONDecoder().decode(DSL.Model.Gestures.Pan.self, from: Data(##"{ "onChanged": [ { "type": "selectTab", "tabId": "{{pan.x}}" } ], "onEnded": 5 }"##.utf8))
        XCTAssertEqual(pan.onChanged?.count, 1)
        XCTAssertNil(pan.onEnded)
        XCTAssertTrue(pan.hasBindings, "actions alone install the recognizer")
        XCTAssertNil(CView.panAxis(pan), "actions bind no axis")
    }

    func testABarComponentSelectionFollowsTheFinger() async throws {
        let barComponent: [String: Any] = ["type": "view", "id": "shellBar", "content": [
            "layout": ["top": 0, "leading": 0, "trailing": 0, "bottom": 0],
            "gestures": ["pan": ["onChanged": [["type": "selectTab",
                "tabId": "{{tabs[min(max(floor(pan.x / (view.width / length(tabs))), 0), length(tabs) - 1)].id}}"]]]],
        ] as [String: Any]]
        let tabs = try await start(Self.envelope(tabs: [
            "tabs": Self.threeTabs,
            "barStyle": ["component": "shellBar", "shape": "floating", "background": "#FFFFFF", "height": 60] as [String: Any],
        ], components: [barComponent]))
        let styled = try XCTUnwrap(all(tabs.view).compactMap { $0 as? StyledTabBarView }.first)
        let view = try XCTUnwrap(all(styled).compactMap { $0 as? CView }.max { $0.bounds.width < $1.bounds.width })
        let width = view.bounds.width
        XCTAssertGreaterThan(width, 100)
        view.handlePan(.began, translation: CGPoint(x: 12, y: 0), velocity: .zero, location: CGPoint(x: width / 6 + 12, y: 30))
        view.handlePan(.changed, translation: CGPoint(x: width * 0.7, y: 0), velocity: .zero, location: CGPoint(x: width / 6 + width * 0.7, y: 30))
        try await wait(0.3)
        XCTAssertEqual(tabs.selectedIndex, 2, "the tab under the finger")
        view.handlePan(.changed, translation: CGPoint(x: width / 3, y: 0), velocity: .zero, location: CGPoint(x: width / 2, y: 30))
        try await wait(0.3)
        XCTAssertEqual(tabs.selectedIndex, 1)
    }

    // MARK: - 7. Sensor housing

    func testSensorHousingFromTheTableAndFromTheSafeArea() {
        func check(_ size: CGSize, _ top: CGFloat, _ expected: CGRect, _ message: String = "", line: UInt = #line) {
            let f = SensorHousing.frame(size: size, safeTop: top)
            for (a, b) in [(f.minX, expected.minX), (f.minY, expected.minY), (f.width, expected.width), (f.height, expected.height)] {
                XCTAssertEqual(a, b, accuracy: 0.01, "\(f) \(message)", line: line)
            }
        }
        check(CGSize(width: 402, height: 874), 62, CGRect(x: 138.335, y: 14, width: 125.33, height: 36.67))
        check(CGSize(width: 390, height: 844), 47, CGRect(x: 114.335, y: 0, width: 161.33, height: 33.67))
        check(CGSize(width: 400, height: 900), 60, CGRect(x: 137.335, y: 12, width: 125.33, height: 36.67), "unknown: an island from the safe area")
        check(CGSize(width: 380, height: 820), 44, CGRect(x: 109, y: 0, width: 162, height: 31), "unknown: a notch")
        check(CGSize(width: 375, height: 667), 20, .zero, "a home button screen")
        check(CGSize(width: 874, height: 402), 0, .zero, "landscape")
    }

    func testScreenSensorHousingIsInScopeAndInNumbersThatFollowTheScreen() async throws {
        _ = try await start(Self.envelope(tabs: ["tabs": Self.threeTabs]))
        let store = try XCTUnwrap((instance as? A8)?.appService?.appVariableStore)
        let screen = try XCTUnwrap(store.getValue(name: "screen") as? [String: Any])
        XCTAssertNotNil((screen["sensorHousing"] as? [String: Any])?["width"] as? Double, "in the screen value")
        // A number that follows the screen reads it.
        try store.setValue(name: "screen", value: ["width": 402.0, "height": 874.0,
                                                   "safeArea": ["top": 62.0, "bottom": 34.0, "left": 0.0, "right": 0.0],
                                                   "sensorHousing": SensorHousing.value(size: CGSize(width: 402, height: 874), safeTop: 62)])
        let data = Data(#"{ "layout": { "top": "{{screen.sensorHousing.y + screen.sensorHousing.height}}" } }"#.utf8)
        let resolved = ScreenNumbers.resolve(data, names: ["screen"], context: VariableContext(store: store))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: resolved) as? [String: Any])
        let top = try XCTUnwrap((json["layout"] as? [String: Any])?["top"] as? Double)
        XCTAssertEqual(top, 50.67, accuracy: 0.01)
    }

    // MARK: - 6. App overlay

    func testOverlayIsAboveTheAppAndModalsAndPassesTouchesThrough() async throws {
        let overlay: [String: Any] = ["type": "view", "id": "tipLayer", "content": [
            "properties": ["isHidden": "{{!showTip}}"],
            "layout": ["top": 0, "leading": 0, "trailing": 0, "bottom": 0],
            "children": [
                ["type": "label", "id": "tipText", "content": ["properties": ["text": "A tip"],
                                                               "layout": ["top": 300, "leading": 20, "width": 200, "height": 40]] as [String: Any]],
                ["type": "view", "id": "tipClose", "content": [
                    "layout": ["top": 400, "leading": 20, "width": 80, "height": 44],
                    "style": ["backgroundColor": "#333333"],
                    "actions": ["tap": [["type": "updateVariable", "variableName": "showTip", "value": false]]],
                ] as [String: Any]],
            ],
        ] as [String: Any]]
        let tabs = try await start(Self.envelope(tabs: ["tabs": Self.threeTabs],
                                                 app: ["overlay": "tipLayer",
                                                       "variables": ["showTip": ["type": "boolean", "initialValue": true]]],
                                                 components: [overlay]))
        _ = tabs
        let root = try XCTUnwrap(window.rootViewController as? App8RootViewController)
        let overlayWindow = try XCTUnwrap(root.overlayWindow, "an overlay window above the app's window")
        XCTAssertGreaterThan(overlayWindow.windowLevel, window.windowLevel)
        XCTAssertFalse(overlayWindow.isHidden)
        overlayWindow.layoutIfNeeded()
        XCTAssertNil(overlayWindow.hitTest(CGPoint(x: 60, y: 320), with: nil), "text passes the touch through")
        XCTAssertNil(overlayWindow.hitTest(CGPoint(x: 300, y: 600), with: nil), "empty space passes it through")
        XCTAssertNotNil(overlayWindow.hitTest(CGPoint(x: 50, y: 420), with: nil), "a part with actions takes it")
        // A modal of the app's stays under the overlay: it is in the app's window.
        let modal = UIViewController()
        root.present(modal, animated: false)
        try await wait(0.3)
        XCTAssertFalse(modal.view.window === overlayWindow, "a modal opens in the app's window, under the overlay window")
        // `isHidden` reads app variables.
        let store = try XCTUnwrap((instance as? A8)?.appService?.appVariableStore)
        try store.setValue(name: "showTip", value: false)
        try await wait(0.3)
        overlayWindow.layoutIfNeeded()
        XCTAssertNil(overlayWindow.hitTest(CGPoint(x: 50, y: 420), with: nil), "hidden: nothing takes touches")
        modal.dismiss(animated: false)
    }

    func testOverlayDecodesLeniently() throws {
        func overlay(_ json: String) throws -> String? {
            try JSONDecoder().decode(DSL.Model.App.self, from: Data("{ \"overlay\": \(json) }".utf8)).overlay?.component
        }
        XCTAssertEqual(try overlay(#""tipLayer""#), "tipLayer")
        XCTAssertEqual(try overlay(#"{ "component": "tipLayer" }"#), "tipLayer")
        XCTAssertNil(try overlay("5"), "anything else: no overlay, the app still loads")
        func level(_ json: String) throws -> DSL.Model.App.Overlay.Level? {
            try JSONDecoder().decode(DSL.Model.App.self, from: Data("{ \"overlay\": \(json) }".utf8)).overlay?.level
        }
        XCTAssertEqual(try level(#""tipLayer""#), .top)
        XCTAssertEqual(try level(#"{ "component": "tipLayer", "level": "belowModals" }"#), .belowModals)
        XCTAssertEqual(try level(#"{ "component": "tipLayer", "level": "middle" }"#), .top, "an unknown level is top")
    }

    func testOverlayBelowModalsIsInTheAppsWindowUnderAModal() async throws {
        let overlay: [String: Any] = ["type": "view", "id": "tipLayer", "content": [
            "layout": ["top": 0, "leading": 0, "trailing": 0, "bottom": 0],
            "children": [["type": "view", "id": "tipClose", "content": [
                "layout": ["top": 400, "leading": 20, "width": 80, "height": 44],
                "style": ["backgroundColor": "#333333"],
                "actions": ["tap": [["type": "updateVariable", "variableName": "showTip", "value": false]]],
            ] as [String: Any]]],
        ] as [String: Any]]
        _ = try await start(Self.envelope(tabs: ["tabs": Self.threeTabs],
                                          app: ["overlay": ["component": "tipLayer", "level": "belowModals"],
                                                "variables": ["showTip": ["type": "boolean", "initialValue": true]]],
                                          components: [overlay]))
        let root = try XCTUnwrap(window.rootViewController as? App8RootViewController)
        XCTAssertNil(root.overlayWindow, "no window of its own")
        let overlayView = try XCTUnwrap(root.overlayView)
        XCTAssertTrue(root.view.subviews.last === overlayView, "above every screen and the tab bar")
        let modal = UIViewController()
        modal.modalPresentationStyle = .overFullScreen
        root.present(modal, animated: false)
        try await wait(0.3)
        // The rest needs UIKit to run the presentation (a test host with a window scene).
        guard modal.view.window === window else { return }
        let modalInWindow = modal.view.convert(modal.view.bounds, to: nil)
        XCTAssertTrue(modalInWindow.contains(CGPoint(x: 50, y: 420)))
        let hit = window.hitTest(CGPoint(x: 50, y: 420), with: nil)
        XCTAssertTrue(hit?.isDescendant(of: modal.view) == true, "the modal is above the overlay; hit \(String(describing: hit))")
        modal.dismiss(animated: false)
    }

    // MARK: - 5. Anchored popup

    private typealias Transition = DSL.Model.ScreenTransition

    private static func popupPresentation(_ edge: Transition.AnchorEdge, pointer: Bool = true) -> Transition.ResolvedModalPresentation {
        var p = Transition.ResolvedModalPresentation(width: .points(200), height: .points(100), align: .center,
                                                     margin: .init(top: 16, bottom: 16, leading: 16, trailing: 16),
                                                     corner: nil, shadow: nil, ignoresSafeArea: false, avoidsKeyboard: true)
        p.edge = edge
        p.spacing = 8
        p.pointer = pointer ? Transition.ModalPointer(width: 16, height: 8, radius: 2) : nil
        return p
    }

    func testAnchoredPopupSitsBesideItsAnchorInsideTheMargins() {
        let bounds = CGRect(x: 0, y: 0, width: 402, height: 874)
        let safe = UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0)
        // Above an anchor near the trailing edge: the card stops at the margin,
        // the pointer still points at the anchor's middle.
        let above = AnchoredPopupLayout.make(anchor: CGRect(x: 300, y: 780, width: 60, height: 44), cardSize: CGSize(width: 200, height: 100),
                                             bounds: bounds, safeArea: safe, presentation: Self.popupPresentation(.top), cornerRadius: 16)
        XCTAssertEqual(above.card.maxY, 780 - 8 - 8, accuracy: 0.01, "spacing and pointer height above the anchor")
        XCTAssertEqual(above.card.maxX, 402 - 16, accuracy: 0.01, "margin from the screen edge")
        XCTAssertEqual(above.frame.height, 108, accuracy: 0.01, "the presented view holds the pointer")
        XCTAssertEqual(above.frame.minX + above.pointerX, 330, accuracy: 0.01, "pointer at the anchor's middle")
        // Below an anchor at the leading edge: the pointer stays clear of the corner.
        let below = AnchoredPopupLayout.make(anchor: CGRect(x: 0, y: 100, width: 20, height: 40), cardSize: CGSize(width: 200, height: 100),
                                             bounds: bounds, safeArea: safe, presentation: Self.popupPresentation(.bottom), cornerRadius: 16)
        XCTAssertEqual(below.card.minY, 140 + 8 + 8, accuracy: 0.01)
        XCTAssertEqual(below.card.minX, 16, accuracy: 0.01)
        XCTAssertEqual(below.pointerX, 16 + 8, accuracy: 0.01, "corner radius + half the pointer from the card's edge")
        XCTAssertEqual(below.frame.minY, below.card.minY - 8, accuracy: 0.01)
        // Without a pointer the card is `spacing` from the anchor.
        let plain = AnchoredPopupLayout.make(anchor: CGRect(x: 100, y: 500, width: 100, height: 40), cardSize: CGSize(width: 200, height: 100),
                                             bounds: bounds, safeArea: safe, presentation: Self.popupPresentation(.top, pointer: false), cornerRadius: 16)
        XCTAssertEqual(plain.card.maxY, 492, accuracy: 0.01)
        XCTAssertEqual(plain.card.midX, 150, accuracy: 0.01)
        XCTAssertEqual(plain.frame, plain.card)
    }

    func testAnchoredPopupFieldsDecodeLeniently() throws {
        let json = #"{ "anchor": { "component": "a" }, "edge": "bottom", "spacing": 6, "pointer": { "width": 20 }, "lift": true, "margin": 12 }"#
        let p = try JSONDecoder().decode(Transition.ModalPresentation.self, from: Data(json.utf8))
        XCTAssertEqual(p.anchor?.component, "a")
        XCTAssertEqual(p.edge, .bottom)
        XCTAssertEqual(p.spacing, 6)
        XCTAssertEqual(p.pointer, Transition.ModalPointer(width: 20, height: 8, radius: 2))
        XCTAssertEqual(p.lift, true)
        let odd = try JSONDecoder().decode(Transition.ModalPresentation.self,
                                           from: Data(#"{ "anchor": 5, "edge": "sideways", "pointer": "big", "lift": "yes" }"#.utf8))
        XCTAssertNil(odd.anchor)
        XCTAssertEqual(odd.edge, .top, "an unknown edge reads as top")
        XCTAssertNil(odd.pointer)
        XCTAssertNil(odd.lift)
    }

    private static func anchorScreen(anchor: [String: Any], onFailure: [[String: Any]] = []) -> [String: Any] {
        var navigation: [String: Any] = [
            "type": "navigation", "nextScreen": "tip",
            "transition": ["preset": "popup", "presentation": [
                "anchor": anchor, "edge": "bottom", "spacing": 6, "width": 220, "height": 90, "corner": 14,
                "pointer": ["width": 18, "height": 9, "radius": 2], "lift": true,
                "shadow": ["layers": [["color": "#000000", "radius": 20, "offset": ["x": 0, "y": 6], "opacity": 0.2]]],
            ] as [String: Any]] as [String: Any],
        ]
        if !onFailure.isEmpty { navigation["onFailure"] = onFailure }
        return screen("one", children: [
            ["type": "view", "id": "anchorButton", "content": [
                "layout": ["top": 300, "leading": 40, "width": 120, "height": 44],
                "style": ["backgroundColor": "#3366FF"],
                "actions": ["tap": [navigation]],
            ] as [String: Any]],
            ["type": "view", "id": "counter", "content": [
                "layout": ["top": 500, "leading": 40, "width": 60, "height": 44],
                "style": ["backgroundColor": "#33AA66"],
                "actions": ["tap": [["type": "updateVariable", "variableName": "taps", "value": "{{taps + 1}}"]]],
            ] as [String: Any]],
        ])
    }

    private func tap(_ id: String) throws {
        let view = try XCTUnwrap(all(window).first { $0.accessibilityIdentifier == id && $0 is AnchorTapForwarding } as? AnchorTapForwarding, "view \(id)")
        view.forwardTap()
    }

    func testAnchoredPopupOpensBelowItsComponentWithAPointerAndLiftsIt() async throws {
        let tabs = try await start(Self.envelope(
            tabs: ["tabs": Self.threeTabs],
            screens: ["one": Self.anchorScreen(anchor: ["component": "anchorButton"]),
                      "tip": Self.screen("tip", children: [Self.label("tipText", "A tip", top: 12)],
                                         extra: ["navigationBar": ["hidden": true], "style": ["backgroundColor": "#FFFFFF"]])],
            app: ["variables": ["taps": ["type": "number", "initialValue": 0]]]))
        let anchor = try XCTUnwrap(all(window).first { $0.accessibilityIdentifier == "anchorButton" })
        let anchorFrame = anchor.convert(anchor.bounds, to: nil)
        try tap("anchorButton")
        try await wait(1.0)
        let modal = try XCTUnwrap(find(ModalViewController.self, in: window.rootViewController), "the popup opened")
        let presentation = try XCTUnwrap(modal.transitionManager?.resolved.presentation)
        XCTAssertEqual(presentation.anchorFrame, anchorFrame, "measured when it opened")
        XCTAssertEqual(presentation.edge, .bottom)
        XCTAssertTrue(presentation.lift)
        XCTAssertEqual(presentation.margin.leading, 16, "16 from the screen edges by default")
        _ = tabs
        // The rest needs UIKit to run the presentation (a test host with a window scene).
        guard let container = modal.presentationController?.containerView else { return }
        let card = modal.view.convert(modal.view.bounds, to: nil)
        XCTAssertEqual(card.width, 220, accuracy: 0.5)
        XCTAssertEqual(card.minY, anchorFrame.maxY + 6, accuracy: 0.5, "spacing below the anchor; the view starts with the pointer")
        XCTAssertEqual(card.height, 90 + 9, accuracy: 0.5)
        XCTAssertEqual(card.minX, 16, accuracy: 0.5)
        let mask = try XCTUnwrap(modal.view.layer.mask as? CAShapeLayer, "card and pointer drawn as one shape")
        XCTAssertTrue(mask.path?.contains(CGPoint(x: anchorFrame.midX - card.minX, y: 5)) == true, "the pointer reaches toward the anchor's middle")
        XCTAssertFalse(mask.path?.contains(CGPoint(x: 2, y: 2)) == true, "beside the pointer, above the card, is clear")
        let lift = try XCTUnwrap(all(container).first { $0.accessibilityIdentifier == "app8.popupAnchor" })
        XCTAssertEqual(lift.convert(lift.bounds, to: nil), anchorFrame)
        // The anchor view itself is drawn above the dimming; the dimming has no hole (0.7.27 correction).
        let snapshot = try XCTUnwrap(lift.subviews.first, "the anchor's own snapshot is above the dimming")
        XCTAssertEqual(snapshot.convert(snapshot.bounds, to: nil), anchorFrame)
        let dimming = try XCTUnwrap(all(container).first { $0.accessibilityIdentifier == "app8.dimming" })
        XCTAssertNil(dimming.layer.mask, "what is behind the anchor stays dimmed")
    }

    func testLiftedTabItemIsTheItemAloneInAComponentBar() {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 64))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
        window.addSubview(root)
        let marker = UIView(frame: CGRect(x: 104, y: 8, width: 92, height: 48))
        let cells = (0..<3).map { UIView(frame: CGRect(x: CGFloat($0) * 100, y: 0, width: 100, height: 64)) }
        root.addSubview(marker)
        cells.forEach(root.addSubview)
        let slot = root.convert(CGRect(x: 100, y: 0, width: 100, height: 64), to: nil)
        XCTAssertTrue(PopupAnchor.itemView(in: root, slot: slot) === cells[1], "the item's own view, not the selection beside it")
    }

    func testAnchoredPopupWithoutItsAnchorDoesNotOpenAndRunsOnFailure() async throws {
        let tabs = try await start(Self.envelope(
            tabs: ["tabs": Self.threeTabs],
            screens: ["one": Self.anchorScreen(anchor: ["component": "notThere"],
                                               onFailure: [["type": "updateVariable", "variableName": "failed", "value": true]]),
                      "tip": Self.screen("tip")],
            app: ["variables": ["taps": ["type": "number", "initialValue": 0], "failed": ["type": "boolean", "initialValue": false]]]))
        try tap("anchorButton")
        try await wait(0.8)
        XCTAssertNil(tabs.presentedViewController)
        XCTAssertNil(find(ModalViewController.self, in: window.rootViewController))
        let store = try XCTUnwrap((instance as? A8)?.appService?.appVariableStore)
        XCTAssertEqual(store.getValue(name: "failed") as? Bool, true, "onFailure ran")
    }

    func testAnchoredPopupOnATabPointsAtTheTab() async throws {
        let tabs = try await start(Self.envelope(
            tabs: ["tabs": Self.threeTabs],
            screens: ["one": Self.anchorScreen(anchor: ["tab": "three"]), "tip": Self.screen("tip")],
            app: ["variables": ["taps": ["type": "number", "initialValue": 0]]]))
        let tabFrame = try XCTUnwrap(tabs.anchorFrame(ofTab: "three"))
        XCTAssertGreaterThan(tabFrame.midX, 402 / 2, "the last tab is on the trailing side")
        XCTAssertNil(tabs.anchorFrame(ofTab: "nope"))
        try tap("anchorButton")
        try await wait(1.0)
        XCTAssertNotNil(find(ModalViewController.self, in: window.rootViewController), "a popup on a tab opens")
    }
}
