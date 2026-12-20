import XCTest
import UIKit
@testable import App8Engine

/// `routes`, `linkHosts`, `openRoute` and `open(link:)` (routes.md), since 0.7.27.
@MainActor
final class RoutesTests: XCTestCase {
    private typealias DS = SearchFillsBarTests.BundleDataSource

    // MARK: - Paths

    private func link(_ path: String) -> RouteLink { RouteLink(path: path)! }

    func testPatternMatchesSegmentsRestAndTrailingSlash() {
        let item = RoutePattern("/items/{id}")!
        XCTAssertEqual(item.match(link("/items/42").path), ["id": "42"])
        XCTAssertEqual(item.match(link("/items/42/").path), ["id": "42"])
        XCTAssertNil(item.match(link("/items").path))
        XCTAssertNil(item.match(link("/items/42/notes").path))
        XCTAssertNil(item.match(link("/Items/42").path), "literals keep their case")

        let docs = RoutePattern("/docs/{rest*}")!
        XCTAssertEqual(docs.match(link("/docs/a/b/c").path), ["rest": "a/b/c"])
        XCTAssertEqual(docs.match(link("/docs").path), ["rest": ""])
        XCTAssertNil(RoutePattern("/{rest*}/x"), "a rest segment must be last")

        XCTAssertEqual(RoutePattern("/")!.match(link("/").path), [:])
    }

    func testLinkDecodesValuesAndQuery() {
        let l = link("/tags/new%20items?sort=new&sort=old&empty")
        XCTAssertEqual(l.path, ["tags", "new items"])
        XCTAssertEqual(l.query, ["sort": "old", "empty": ""])
        let values = RoutePattern("/tags/{tag}")!.match(l.path)!
        let scope = l.scopeValue(values: values)
        XCTAssertEqual(scope["tag"] as? String, "new items")
        XCTAssertEqual((scope["query"] as? [String: String])?["sort"], "old")
    }

    func testOnlyLinksOfTheAppAreConsidered() {
        let hosts = ["example.com"]
        XCTAssertEqual(RouteLink(url: URL(string: "https://EXAMPLE.com/items/1")!, linkHosts: hosts, allowCustomScheme: true)?.path, ["items", "1"])
        XCTAssertEqual(RouteLink(url: URL(string: "http://example.com:8080/items/1")!, linkHosts: hosts, allowCustomScheme: true)?.path, ["items", "1"])
        XCTAssertNil(RouteLink(url: URL(string: "https://www.example.com/items/1")!, linkHosts: hosts, allowCustomScheme: true))
        XCTAssertNil(RouteLink(url: URL(string: "https://other.org/items/1")!, linkHosts: hosts, allowCustomScheme: true))
        XCTAssertEqual(RouteLink(url: URL(string: "tasks://items/7?x=1")!, linkHosts: hosts, allowCustomScheme: true)?.path, ["items", "7"])
        XCTAssertNil(RouteLink(url: URL(string: "tasks://items/7")!, linkHosts: hosts, allowCustomScheme: false))
        XCTAssertEqual(RouteLink(url: URL(string: "/items/9")!, linkHosts: [], allowCustomScheme: false)?.path, ["items", "9"])
        XCTAssertNil(RouteLink(path: "items/9"), "a bare path starts with /")
    }

    // MARK: - App

    private static func screen(_ id: String, params: [String] = []) -> [String: Any] {
        var children: [Any] = []
        for p in params {
            children.append(["type": "label", "id": "\(id)-\(p)", "content": [
                "properties": ["text": "{{\(p)}}"], "layout": ["top": 100, "leading": 16]
            ] as [String: Any]])
        }
        return ["type": "screen", "id": id, "content": ["navigationBar": ["title": id], "children": children] as [String: Any]]
    }

    private static func envelope(routes: [[String: Any]], variables: [String: Any] = [:]) -> [String: Any] {
        let app: [String: Any] = [
            "title": "Routes", "defaultUserInterfaceStyle": "light",
            "navigation": ["startFlow": "f", "flows": [["id": "f", "startScreen": "tabs"]]],
            "variables": variables,
            "linkHosts": ["example.com"],
            "routes": routes
        ]
        let tabs: [String: Any] = ["type": "tabBarScreen", "id": "tabs", "content": ["initialTab": "tasks", "tabs": [
            ["id": "tasks", "label": "Tasks", "icon": "checklist", "screen": "taskList"],
            ["id": "events", "label": "Events", "icon": "calendar", "screen": "eventList"]
        ]]]
        return ["bundle": [
            "app": app, "styles": [], "components": [],
            "screens": [
                "tabs": tabs,
                "taskList": screen("taskList"), "eventList": screen("eventList"),
                "task": screen("task", params: ["taskId"]), "taskNotes": screen("taskNotes"),
                "event": screen("event", params: ["eventId"]), "newTask": screen("newTask")
            ] as [String: Any]
        ] as [String: Any]]
    }

    private static let routes: [[String: Any]] = [
        ["path": "/tasks/{id}", "tab": "tasks", "popToRoot": true, "push": [["screen": "task", "params": ["taskId": "{{route.id}}"]]]],
        ["path": "/tasks/{id}/notes", "tab": "tasks", "popToRoot": true, "push": [
            ["screen": "task", "params": ["taskId": "{{route.id}}"]], ["screen": "taskNotes"]
        ]],
        ["path": "/events", "tab": "events", "popToRoot": true],
        ["path": "/events/{id}", "condition": "{{signedIn}}", "pending": true, "tab": "events", "popToRoot": true,
         "push": [["screen": "event", "params": ["eventId": "{{route.id}}"]]]],
        ["path": "/new", "present": ["screen": "newTask", "presentation": "sheet"]],
        ["path": "/mark/{id}", "action": ["type": "updateVariable", "variableName": "marked", "value": "{{route.id}}"]],
        ["path": "/help", "condition": "{{signedIn}}", "tab": "events"],
        ["path": "/help", "tab": "tasks"]
    ]

    private var window: UIWindow?
    private var instance: App8.Instance?

    override func tearDown() async throws {
        window?.rootViewController = nil
        window = nil
        instance = nil
        try await super.tearDown()
    }

    private func start(routes: [[String: Any]] = RoutesTests.routes, variables: [String: Any] = ["signedIn": ["type": "boolean", "initialValue": true], "marked": ["type": "string", "initialValue": ""]], link: URL? = nil) async throws -> App8.Instance {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.makeKeyAndVisible()
        let instance = App8.instance(dataSource: try DS(envelope: Self.envelope(routes: routes, variables: variables)))
        if let link { XCTAssertTrue(instance.open(link: link), "kept before the app starts") }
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

    private var tabBar: TabBarScreenViewController? { find(TabBarScreenViewController.self, in: window?.rootViewController) }
    private var stack: [String] {
        (tabBar?.selectedNavigationController?.viewControllers ?? []).compactMap { ($0 as? ScreenViewController)?.screenId }
    }
    private var flow: FlowViewController? { find(FlowViewController.self, in: window?.rootViewController) }
    private var app8: A8 { instance as! A8 }

    func testPushRouteSelectsTabPopsAndPushesInOneMove() async throws {
        let instance = try await start()
        XCTAssertTrue(instance.open(link: URL(string: "https://example.com/tasks/42")!))
        try await wait()
        XCTAssertEqual(stack, ["taskList", "task"])
        let top = tabBar?.selectedNavigationController?.topViewController as? ScreenViewController
        XCTAssertEqual(top?.navigationParams["taskId"] as? String, "42")

        // The same link again: the screen is on top with the same params.
        let before = tabBar?.selectedNavigationController?.topViewController
        XCTAssertTrue(instance.open(link: URL(string: "/tasks/42")!))
        try await wait()
        XCTAssertTrue(tabBar?.selectedNavigationController?.topViewController === before, "not opened twice")

        // Two pushes after a pop to the root: one stack, the last screen on top.
        XCTAssertTrue(instance.open(link: URL(string: "/tasks/7/notes")!))
        try await wait()
        XCTAssertEqual(stack, ["taskList", "task", "taskNotes"])
        let middle = tabBar?.selectedNavigationController?.viewControllers[1] as? ScreenViewController
        XCTAssertEqual(middle?.navigationParams["taskId"] as? String, "7")
    }

    /// G (0.7.27): a route's `action` runs on the screen the route pushed, once
    /// the push has finished (open a screen, then a dialogue on it).
    func testRouteActionRunsOnThePushedScreenAfterThePush() async throws {
        var routes = Self.routes
        routes.append(["path": "/tasks/{id}/ask", "tab": "tasks", "popToRoot": true,
                       "push": [["screen": "task", "params": ["taskId": "{{route.id}}"]]],
                       "action": ["type": "emit", "name": "route.asked", "payload": ["id": "{{route.id}}"]]])
        let instance = try await start(routes: routes)
        var seen: [(screen: String?, settled: Bool)] = []
        let subscription = app8.context.eventBus.subscribe { [weak self] event in
            guard event.name == "route.asked" else { return }
            let nav = self?.tabBar?.selectedNavigationController
            seen.append(((nav?.topViewController as? ScreenViewController)?.screenId, nav?.transitionCoordinator == nil))
        }
        XCTAssertTrue(instance.open(link: URL(string: "/tasks/9/ask")!))
        try await wait(1.5)
        XCTAssertEqual(stack, ["taskList", "task"])
        XCTAssertEqual(seen.count, 1)
        XCTAssertEqual(seen.first?.screen, "task", "the action runs with the pushed screen on top")
        XCTAssertEqual(seen.first?.settled, true, "after the push has finished")
        withExtendedLifetime(subscription) {}
    }

    func testTabRouteAndUnknownPath() async throws {
        let instance = try await start()
        XCTAssertTrue(instance.open(link: URL(string: "tasks://events")!))
        try await wait()
        XCTAssertEqual(tabBar?.selectedIndex, 1)
        XCTAssertEqual(stack, ["eventList"])

        XCTAssertFalse(instance.open(link: URL(string: "/nowhere/1")!))
        XCTAssertFalse(instance.open(link: URL(string: "https://other.org/tasks/1")!))
        XCTAssertFalse(instance.open(link: URL(string: "mailto:someone@example.com")!))
        try await wait(0.5)
        XCTAssertEqual(tabBar?.selectedIndex, 1, "an unknown link changes nothing")
    }

    func testPresentRouteAndNotTwice() async throws {
        let instance = try await start()
        XCTAssertTrue(instance.open(link: URL(string: "/new")!))
        try await wait()
        let modal = flow?.presentedModal
        XCTAssertEqual(modal?.rootScreenViewController?.screenId, "newTask")
        XCTAssertTrue(instance.open(link: URL(string: "/new")!))
        try await wait()
        XCTAssertTrue(flow?.presentedModal === modal, "the same screen is not presented again")

        // A push route closes the modal first.
        XCTAssertTrue(instance.open(link: URL(string: "/tasks/3")!))
        let started = Date()
        while flow?.presentedModal != nil || stack != ["taskList", "task"], Date().timeIntervalSince(started) < 8 {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        // No timing check: a window without a scene (unit tests) never ends a sheet
        // presentation, so the engine's own time limits for closing it apply here.
        XCTAssertNil(flow?.presentedModal)
        XCTAssertEqual(stack, ["taskList", "task"])
    }

    func testConditionFallsThroughToNextRoute() async throws {
        let instance = try await start(variables: ["signedIn": ["type": "boolean", "initialValue": false]])
        XCTAssertTrue(instance.open(link: URL(string: "/help")!))
        try await wait()
        XCTAssertEqual(tabBar?.selectedIndex, 0, "the second /help route (tasks) applies")
    }

    func testPendingLinkOpensWhenConditionHolds() async throws {
        let instance = try await start(variables: ["signedIn": ["type": "boolean", "initialValue": false]])
        XCTAssertTrue(instance.open(link: URL(string: "/events/5")!), "a waiting link counts as matched")
        try await wait(0.5)
        XCTAssertEqual(stack, ["taskList"])
        // Newest link only.
        XCTAssertTrue(instance.open(link: URL(string: "/events/6")!))
        try app8.appService!.appVariableStore.setValue(name: "signedIn", value: true)
        try await wait(1.5)
        XCTAssertEqual(tabBar?.selectedIndex, 1)
        XCTAssertEqual(stack, ["eventList", "event"])
        let top = tabBar?.selectedNavigationController?.topViewController as? ScreenViewController
        XCTAssertEqual(top?.navigationParams["eventId"] as? String, "6")
    }

    func testLinkBeforeStartOpensWithFirstScreen() async throws {
        _ = try await start(link: URL(string: "https://example.com/tasks/11")!)
        try await wait()
        XCTAssertEqual(stack, ["taskList", "task"])
    }

    func testValuesFromALinkAreData() async throws {
        let instance = try await start(variables: [
            "signedIn": ["type": "boolean", "initialValue": true],
            "marked": ["type": "string", "initialValue": ""],
            "secret": ["type": "string", "initialValue": "s3cret"]
        ])
        XCTAssertTrue(instance.open(link: URL(string: "/tasks/%7B%7Bsecret%7D%7D")!))
        try await wait()
        let top = tabBar?.selectedNavigationController?.topViewController as? ScreenViewController
        XCTAssertEqual(top?.navigationParams["taskId"] as? String, "{{secret}}")
        let label = findLabel(in: top?.view, text: "s3cret")
        XCTAssertNil(label, "the param is never evaluated on the screen either")

        XCTAssertTrue(instance.open(link: URL(string: "/mark/%7B%7Bsecret%7D%7D")!))
        try await wait()
        XCTAssertEqual(app8.appService!.appVariableStore.getValue(name: "marked") as? String, "{{secret}}")
    }

    private func findLabel(in view: UIView?, text: String) -> UILabel? {
        guard let view else { return nil }
        if let l = view as? UILabel, l.text == text { return l }
        for sub in view.subviews { if let hit = findLabel(in: sub, text: text) { return hit } }
        return nil
    }

    func testOpenRouteActionAndOpenURLIntoTheApp() async throws {
        let instance = try await start()
        _ = instance
        let router = app8.context.router!
        XCTAssertTrue(router.open(path: "/events"))
        try await wait()
        XCTAssertEqual(tabBar?.selectedIndex, 1)
        XCTAssertTrue(router.openIfAppLink(URL(string: "https://example.com/tasks/2")!))
        XCTAssertFalse(router.openIfAppLink(URL(string: "https://example.com/elsewhere")!), "no route: the URL opens as before")
        XCTAssertFalse(router.openIfAppLink(URL(string: "tasks://tasks/2")!), "openURL only routes web links")
        try await wait()
        XCTAssertEqual(stack, ["taskList", "task"])
    }

    func testRoutesDecodeLeniently() throws {
        let json = """
        { "title": "T", "linkHosts": ["example.com"], "routes": [
          { "path": "/a", "push": [ { "screen": "x" }, { "nope": 1 } ], "pending": "yes" },
          { "nope": true },
          { "path": "/b/{rest*}", "present": { "screen": "y", "presentation": "fullScreen" } }
        ] }
        """
        let app = try JSONDecoder().decode(DSL.Model.App.self, from: Data(json.utf8))
        let routes = app.routes?.elements ?? []
        XCTAssertEqual(routes.map(\.path), ["/a", "/b/{rest*}"])
        XCTAssertEqual(routes[0].push.map(\.screen), ["x"])
        XCTAssertFalse(routes[0].pending)
        XCTAssertEqual(routes[1].present?.presentation, .fullScreen)
    }
}
