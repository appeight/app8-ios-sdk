import XCTest
import UIKit
@testable import App8Engine

/// A pushed screen whose list is fed by data that is already there (an app
/// variable, an app query that has loaded, a screen variable) shows its rows
/// from the first frame of the push, as a native list does, not once the push
/// has ended. Counted in display frames, sampled with a display link, for every
/// list shape in a plain stack, in a tab and with a custom slide. Row pictures
/// the data source served before are there in the first frame too.
@MainActor
final class PushDataFramesTests: XCTestCase {
    /// The bundle, plus a small picture for every asset name.
    final class DS: App8DataSource, @unchecked Sendable {
        let bundle: SearchFillsBarTests.BundleDataSource
        static let png: Data = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { ctx in
            UIColor.black.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        init(envelope: [String: Any]) throws { bundle = try .init(envelope: envelope) }
        func getApp() async throws -> Data { try await bundle.getApp() }
        func getStyles() async throws -> [Data] { try await bundle.getStyles() }
        func getComponents() async throws -> [Data] { try await bundle.getComponents() }
        func getComponent(componentId: String) async throws -> Data { try await bundle.getComponent(componentId: componentId) }
        func getScreen(screenId: String) async throws -> Data { try await bundle.getScreen(screenId: screenId) }
        func getDatasource(screenId: String, datasourceId: String) async throws -> Data { try await bundle.getDatasource(screenId: screenId, datasourceId: datasourceId) }
        func getAsset(assetId: String?, assetName: String?) async throws -> Data? { Self.png }
        func getAllScreenIds() async throws -> [String]? { try await bundle.getAllScreenIds() }
    }

    private static let rows: [[String: Any]] = (1...12).map { ["id": "t\($0)", "title": "Task \($0)"] }

    enum Shape: String, CaseIterable { case fixed, selfSizing, grid, inScroll, sections, changes, states, horizontal, image, remoteImage, chrome }

    private static func listScreen(_ id: String, data: [String: Any], variables: [String: Any] = [:], shape: Shape = .fixed) -> [String: Any] {
        var label: [String: Any] = ["leading": 16, "trailing": 16, "top": 0, "bottom": 0]
        if shape == .fixed { label["height"] = 44 }
        var properties = data
        var layout: [String: Any] = ["type": "vertical", "leading": 0, "trailing": 0, "top": 0, "bottom": 0]
        if shape == .grid { properties["layout"] = ["type": "grid", "columns": 2, "itemHeight": 60] }
        if shape == .sections, let expr = data["data"] {
            properties = ["sectionDefinitions": [["key": "all", "data": expr]]]
        }
        if shape == .inScroll { layout = ["leading": 0, "trailing": 0, "top": 0] }
        if shape == .changes { properties["changes"] = ["duration": 0.3] }
        if shape == .horizontal {
            properties["layout"] = ["type": "horizontal", "itemWidth": 140, "itemHeight": 60]
            layout = ["leading": 0, "trailing": 0, "top": 0, "height": 300]
        }
        var extra: [String: Any] = [:]
        var navigationBar: [String: Any] = ["title": "Tasks"]
        if shape == .chrome {
            navigationBar["largeTitle"] = true
            navigationBar["search"] = ["placeholder": "Search", "bindVariable": "q"] as [String: Any]
        }
        if shape == .chrome { properties["pullToRefresh"] = true; properties["pagination"] = ["enabled": true] }
        if shape == .states {
            let state = { (t: String) -> [String: Any] in ["type": "label", "id": t, "content": ["properties": ["text": t]]] }
            extra = ["emptyState": state("empty"), "loadingState": state("loading")]
        }
        let list: [String: Any] = [
            "id": "list", "type": "collection", "content": [
                "properties": properties,
                "layout": layout,
                "template": shape == .image || shape == .remoteImage ? imageRow(remote: shape == .remoteImage) : ["type": "label", "id": "row", "content": [
                    "properties": ["text": "{{item.title}}"], "layout": label
                ]]
            ].merging(extra) { a, _ in a }
        ]
        let child: [String: Any] = shape == .inScroll
            ? ["id": "scroll", "type": "scrollView", "content": [
                "layout": ["leading": 0, "trailing": 0, "top": 0, "bottom": 0],
                "children": [["id": "stack", "type": "stackView", "content": [
                    "properties": ["axis": "vertical"],
                    "layout": ["leading": 0, "trailing": 0, "top": 0, "bottom": 0, "width": "100%"],
                    "children": [list]
                ]]]
            ]]
            : list
        return ["type": "screen", "id": id, "content": [
            "navigationBar": navigationBar,
            "variables": variables,
            "children": [child]
        ]]
    }

    /// A row with a picture and a title; the picture is served by the data source.
    private static func imageRow(remote: Bool) -> [String: Any] {
        ["type": "view", "id": "row", "content": [
            "layout": ["height": 60],
            "children": [
                ["type": "image", "id": "pic", "content": [
                    "properties": remote ? ["url": "https://img.example.com/{{item.id}}.png"] : ["asset": "pic-{{item.id}}"],
                    "layout": ["leading": 16, "top": 8, "width": 44, "height": 44]
                ]],
                ["type": "label", "id": "title", "content": [
                    "properties": ["text": "{{item.title}}"],
                    "layout": ["leading": 72, "trailing": 16, "top": 8, "bottom": 8]
                ]]
            ]
        ]]
    }

    /// Every list screen: data source × shape.
    private static func listScreens() -> [String: Any] {
        var screens: [String: Any] = [:]
        for shape in Shape.allCases {
            screens["app-\(shape)"] = listScreen("app-\(shape)", data: ["data": "{{tasks}}"], shape: shape)
            screens["screen-\(shape)"] = listScreen("screen-\(shape)", data: ["data": "{{own}}"], variables: ["own": ["type": "array", "initialValue": rows]], shape: shape)
            if shape != .sections {
                screens["query-\(shape)"] = listScreen("query-\(shape)", data: ["query": "taskQuery"], shape: shape)
            }
        }
        return screens
    }

    static var startScreen = "home"

    private static func envelope(tabs: Bool, slide: Bool = false) -> [String: Any] {
        var app: [String: Any] = [
            "title": "T", "defaultUserInterfaceStyle": "light",
            "navigation": ["startFlow": "f", "flows": [["id": "f", "startScreen": tabs ? "tabs" : startScreen]]],
            "operations": ["listTasks": ["method": "GET", "url": "https://api.example.com/tasks", "result": "{{response.body.items}}"]],
            "variables": [
                "tasks": ["type": "array", "initialValue": rows],
                "taskQuery": ["type": "object", "query": ["operation": "listTasks", "load": "auto"]]
            ]
        ]
        if slide { app["defaultTransition"] = ["preset": "slide"] }
        let home: [String: Any] = ["type": "screen", "id": "home", "content": ["navigationBar": ["title": "Home"], "children": [] as [Any]]]
        let tabBar: [String: Any] = ["type": "tabBarScreen", "id": "tabs", "content": ["tabs": [
            ["id": "a", "label": "A", "icon": "house", "screen": "home"],
            ["id": "b", "label": "B", "icon": "star", "screen": "home"]
        ]]]
        var screens = listScreens()
        // Control: rows that arrive only once the screen has appeared.
        var late = listScreen("late", data: ["data": "{{own}}"], variables: ["own": ["type": "array", "initialValue": [] as [Any]]])
        var lateContent = late["content"] as! [String: Any]
        lateContent["onEvent"] = [["event": "timer", "delay": 1.0, "action": ["type": "updateVariable", "variableName": "own", "value": "{{tasks}}"]]]
        late["content"] = lateContent
        screens["late"] = late
        screens["home"] = home
        screens["tabs"] = tabBar
        return ["bundle": ["app": app, "styles": [], "components": [], "screens": screens] as [String: Any]]
    }

    private var window: UIWindow!
    private var instance: A8?

    override func setUp() async throws {
        try await start(tabs: false)
    }

    private func start(tabs: Bool, slide: Bool = false) async throws {
        window?.rootViewController = nil
        let body = try JSONSerialization.data(withJSONObject: ["items": Self.rows])
        StubURLProtocol.handler = { _ in (200, ["Content-Type": "application/json"], body) }
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.makeKeyAndVisible()
        let instance = App8.instance(dataSource: try DS(envelope: Self.envelope(tabs: tabs, slide: slide)))
        self.instance = instance as? A8
        self.instance?.context.urlSession = StubURLProtocol.session()
        window.rootViewController = try await instance.startApp()
        window.layoutIfNeeded()
        for _ in 0..<6 { try await Task.sleep(nanoseconds: 100_000_000) }
    }

    override func tearDown() async throws {
        window?.rootViewController = nil
        window = nil
        instance = nil
        StubURLProtocol.handler = nil
    }

    private func views(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(views) }

    private var nav: UINavigationController? {
        views(window).compactMap { $0.next as? ScreenViewController }.first?.navigationController
    }

    /// True when the top screen's first row is complete: laid out, in the
    /// window, not hidden, with its text and its picture (if it has one). Where
    /// on screen it is does not matter: a slide brings rows in from the edge.
    private static func rowsShown(in nav: UINavigationController, window: UIWindow) -> Bool {
        guard nav.viewControllers.count > 1, let top = nav.viewControllers.last, top.isViewLoaded else { return false }
        func all(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(all) }
        guard let list = all(top.view).compactMap({ $0 as? UICollectionView }).first, list.window != nil else { return false }
        // Cells of a horizontal section live in UIKit's own inner scroller.
        let cells = all(list).compactMap { $0 as? UICollectionViewCell }.filter { !$0.isHidden && $0.bounds.height > 1 }
        guard let first = cells.min(by: { a, b in
            let fa = a.convert(a.bounds, to: list), fb = b.convert(b.bounds, to: list)
            return (fa.minY, fa.minX) < (fb.minY, fb.minX)
        }) else { return false }
        let parts = all(first)
        let text = parts.contains { ($0 as? UILabel)?.text?.isEmpty == false && drawn($0, in: window) }
        let pictures = parts.compactMap { $0 as? UIImageView }
        return text && pictures.allSatisfy { $0.image != nil }
    }

    /// True when nothing hides `view` in the presentation tree and it has a size.
    static func drawn(_ view: UIView, in window: UIWindow) -> Bool {
        var v: UIView? = view
        while let current = v, current !== window {
            if current.isHidden || (current.layer.presentation()?.opacity ?? current.layer.opacity) < 0.05 { return false }
            v = current.superview
        }
        return v === window && view.bounds.width > 1 && view.bounds.height > 1
    }

    /// True when `view` is drawn now: no hidden or transparent ancestor in the
    /// presentation tree, and its presented frame inside the window.
    static func onScreen(_ view: UIView, in window: UIWindow) -> Bool {
        var v: UIView? = view
        while let current = v {
            if current.isHidden || (current.layer.presentation()?.opacity ?? current.layer.opacity) < 0.05 { return false }
            if current === window { break }
            v = current.superview
        }
        guard v === window, let p = view.layer.presentation(), let w = window.layer.presentation() else { return false }
        let frame = p.convert(p.bounds, to: w)
        return frame.width > 1 && frame.height > 1 && frame.intersects(window.bounds.insetBy(dx: 0, dy: 0))
    }

    struct Timeline {
        var describe: String { "screen at frame \(firstScreenFrame.map(String.init) ?? "never"), rows at \(firstRowFrame.map(String.init) ?? "never"), push \(pushFrames) frames" }
        var pushFrames = 0; var firstRowFrame: Int?; var firstScreenFrame: Int?
    }

    /// Pushes `screen` and counts display frames from the first frame of the
    /// push to its end, noting the first one that showed rows.
    private func push(_ screen: String) async throws -> Timeline {
        let nav = try XCTUnwrap(nav)
        let sampler = FrameSampler { [window] in
            let shown = Self.rowsShown(in: nav, window: window!)
            let screen = nav.viewControllers.count > 1 && nav.viewControllers.last!.isViewLoaded && Self.onScreen(nav.viewControllers.last!.view, in: window!)
            return (nav.transitionCoordinator != nil, shown, screen)
        }
        sampler.start()
        NotificationCenter.default.post(name: .app8NavigationRequest, object: NavigationRequest(type: .push(screenId: screen, params: [:])))
        for _ in 0..<60 {
            if sampler.ended { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        sampler.stop()
        XCTAssertTrue(sampler.ended, "the push ran")
        return Timeline(pushFrames: sampler.transitionFrames, firstRowFrame: sampler.firstRowFrame, firstScreenFrame: sampler.firstScreenFrame)
    }

    private func assertRowsDuringPush(_ screen: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        let t = try await push(screen)
        print("push-frames \(screen): \(t.describe)")
        let first = try XCTUnwrap(t.firstRowFrame, "rows shown during the push", file: file, line: line)
        XCTAssertGreaterThan(t.pushFrames, 4, "an animated push", file: file, line: line)
        XCTAssertLessThanOrEqual(first, t.firstScreenFrame ?? 0, "rows in the screen's first frame of the push", file: file, line: line)
    }

    func testAppVariableRowsShowDuringThePush() async throws {
        try await assertRowsDuringPush("app-fixed")
    }

    func testLoadedAppQueryRowsShowDuringThePush() async throws {
        let store = try XCTUnwrap(instance?.appService?.appVariableStore)
        for _ in 0..<30 where (store.getValue(name: "taskQuery") as? [String: Any])?["status"] as? String != "loaded" {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertEqual((store.getValue(name: "taskQuery") as? [String: Any])?["status"] as? String, "loaded")
        try await assertRowsDuringPush("query-fixed")
    }

    private func pop() async throws {
        let nav = try XCTUnwrap(nav)
        NotificationCenter.default.post(name: .app8NavigationRequest, object: NavigationRequest(type: .pop))
        for _ in 0..<40 {
            if nav.viewControllers.count == 1, nav.transitionCoordinator == nil { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try await Task.sleep(nanoseconds: 200_000_000)
    }

    static var modes: [(Bool, Bool)] = [(false, false), (true, false), (false, true)]

    /// Every shape and source, in a plain stack and in a tab.
    func testEveryListShapeShowsRowsDuringThePush() async throws {
        for (tabs, slide) in Self.modes {
            try await start(tabs: tabs, slide: slide)
            try await Task.sleep(nanoseconds: 500_000_000)
            for id in Self.listScreens().keys.sorted() {
                let t = try await push(id)
                let mode = tabs ? "tab" : slide ? "slide" : "stack"
                print("push-frames \(mode) \(id): \(t.describe)")
                // Pictures the data source serves for the first time load while the screen slides in.
                if !id.hasSuffix("mage") {
                    XCTAssertLessThanOrEqual(t.firstRowFrame ?? 99, t.firstScreenFrame ?? 0, "\(mode) \(id)")
                }
                try await pop()
            }
        }
    }

    /// The probe itself: rows set by a timer after the push show late.
    func testProbeSeesRowsThatArriveLate() async throws {
        let t = try await push("late")
        print("push-frames control late: \(t.describe)")
        XCTAssertTrue(t.firstRowFrame == nil, "rows set after the push are not seen during it")
    }

    /// Row pictures the data source served before (the same items on the
    /// screen before, or the same screen opened again) are in the first frame.
    func testPicturesShownBeforeAreInTheFirstFrameOfThePush() async throws {
        for (tabs, slide) in Self.modes {
            try await start(tabs: tabs, slide: slide)
            let mode = tabs ? "tab" : slide ? "slide" : "stack"
            for id in ["app-image", "query-remoteImage"] {
                let cold = try await push(id)
                try await pop()
                let warm = try await push(id)
                try await pop()
                print("push-frames pictures \(mode) \(id): first \(cold.describe); again \(warm.describe)")
                XCTAssertLessThanOrEqual(warm.firstRowFrame ?? 99, warm.firstScreenFrame ?? 0, "\(mode) \(id) again")
            }
        }
    }

    func testScreenVariableRowsShowDuringThePush() async throws {
        try await assertRowsDuringPush("screen-fixed")
    }
}

/// Samples a condition once per display frame and counts the frames of a transition.
@MainActor
final class FrameSampler: NSObject {
    private let probe: () -> (inTransition: Bool, rows: Bool, screen: Bool)
    private var link: CADisplayLink?
    private(set) var transitionFrames = 0
    private(set) var firstRowFrame: Int?
    private(set) var firstScreenFrame: Int?
    private(set) var ended = false
    private var started = false

    init(_ probe: @escaping () -> (inTransition: Bool, rows: Bool, screen: Bool)) { self.probe = probe }

    func start() {
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() { link?.invalidate(); link = nil }

    @objc private func tick() {
        let (inTransition, rows, screen) = probe()
        if inTransition { started = true }
        guard started, !ended else { return }
        if rows, firstRowFrame == nil { firstRowFrame = transitionFrames }
        if screen, firstScreenFrame == nil { firstScreenFrame = transitionFrames }
        if !inTransition { ended = true; return }
        transitionFrames += 1
    }
}
