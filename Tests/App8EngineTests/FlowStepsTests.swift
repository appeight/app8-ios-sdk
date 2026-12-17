import XCTest
import UIKit
@testable import App8Engine

/// `flows` and the `flow` action (flows.md), since 0.7.27: the first step
/// whose `when` holds is shown; nothing about a current step is stored.
@MainActor
final class FlowStepsTests: XCTestCase {
    private typealias DS = SearchFillsBarTests.BundleDataSource

    private static func screen(_ id: String) -> [String: Any] {
        ["type": "screen", "id": id, "content": ["navigationBar": ["title": id], "children": [] as [Any]] as [String: Any]]
    }

    private static func envelope(history: String = "push", ageTransition: Bool = false) -> [String: Any] {
        var age: [String: Any] = ["id": "age", "screen": "askAge", "when": "{{age < 18}}"]
        if ageTransition { age["presentation"] = "sheet" }
        let app: [String: Any] = [
            "title": "Flows", "defaultUserInterfaceStyle": "light",
            "navigation": ["startFlow": "f", "flows": [["id": "f", "startScreen": "home"]]],
            "variables": [
                "name": ["type": "string", "initialValue": ""],
                "age": ["type": "number", "initialValue": 12],
                "marked": ["type": "boolean", "initialValue": false],
                "loading": ["type": "boolean", "initialValue": false],
                "finished": ["type": "boolean", "initialValue": false]
            ],
            "flows": ["setup": [
                "steps": [
                    ["id": "name", "screen": "askName", "when": "{{!name}}"],
                    ["id": "mark", "run": [["type": "updateVariable", "variableName": "marked", "value": true]], "when": "{{!marked}}"],
                    age
                ],
                "done": [["type": "updateVariable", "variableName": "finished", "value": true]],
                "pending": "{{loading}}",
                "history": history
            ]]
        ]
        return ["bundle": [
            "app": app, "styles": [], "components": [],
            "screens": ["home": screen("home"), "askName": screen("askName"), "askAge": screen("askAge")] as [String: Any]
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

    private func start(_ envelope: [String: Any] = FlowStepsTests.envelope()) async throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.makeKeyAndVisible()
        let instance = App8.instance(dataSource: try DS(envelope: envelope))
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

    private var flowVC: FlowViewController? { find(FlowViewController.self, in: window?.rootViewController) }
    private var app8: A8 { instance as! A8 }
    private var store: VariableStore { app8.appService!.appVariableStore }
    private var top: String? { flowVC?.presentedModal?.topScreenViewController?.screenId ?? flowVC?.topScreenViewController?.screenId }
    private var stack: [String] {
        (flowVC?.topScreenViewController?.navigationController?.viewControllers ?? []).compactMap { ($0 as? ScreenViewController)?.screenId }
    }

    private func run(_ json: String) throws {
        let list = try JSONDecoder().decode(DSL.Model.ActionList.self, from: Data(json.utf8))
        let screen = try XCTUnwrap(flowVC?.presentedModal?.topScreenViewController ?? flowVC?.topScreenViewController)
        for action in list.actions { screen.routeActionRunner?(action, VariableContext(store: store)) }
    }

    private func read(_ path: String) -> Any? {
        let flow = store.getValue(name: "flow") as? [String: Any]
        return (flow?["setup"] as? [String: Any])?[path]
    }

    func testFirstTrueStepThenRunStepsThenDone() async throws {
        try await start()
        try run(#"{ "type": "flow", "flow": "setup" }"#)
        try await wait()
        XCTAssertEqual(top, "askName")
        XCTAssertEqual(read("step") as? String, "name")
        XCTAssertEqual(read("index") as? Double, 0)
        XCTAssertEqual(read("count") as? Double, 3)
        // The step on show: nothing happens.
        try run(#"{ "type": "flow", "flow": "setup" }"#)
        try await wait(0.5)
        XCTAssertEqual(stack, ["home", "askName"])
        // Writes before it count; the run step runs and the list goes on.
        try run(#"[ { "type": "updateVariable", "variableName": "name", "value": "Ada" }, { "type": "flow", "flow": "setup", "from": "name" } ]"#)
        try await wait()
        XCTAssertEqual(store.getValue(name: "marked") as? Bool, true)
        XCTAssertEqual(top, "askAge")
        XCTAssertEqual(read("index") as? Double, 2, "index keeps the run's starting steps")
        XCTAssertEqual(stack, ["home", "askName", "askAge"], "history push keeps the step under it")
        try run(#"[ { "type": "updateVariable", "variableName": "age", "value": 30 }, { "type": "flow", "flow": "setup", "from": "age" } ]"#)
        try await wait(0.3)
        XCTAssertEqual(store.getValue(name: "finished") as? Bool, true)
        XCTAssertEqual(read("step") as? String, "")
    }

    func testPendingWaits() async throws {
        try await start()
        try store.setValue(name: "loading", value: true)
        try run(#"{ "type": "flow", "flow": "setup" }"#)
        try await wait(0.5)
        XCTAssertEqual(top, "home")
        XCTAssertEqual(read("isPending") as? Bool, true)
        try store.setValue(name: "loading", value: false)
        try await wait()
        XCTAssertEqual(read("isPending") as? Bool, false)
        XCTAssertEqual(top, "askName")
    }

    func testHistoryReplace() async throws {
        try await start(Self.envelope(history: "replace"))
        try run(#"{ "type": "flow", "flow": "setup" }"#)
        try await wait()
        try run(#"[ { "type": "updateVariable", "variableName": "name", "value": "Ada" }, { "type": "flow", "flow": "setup", "from": "name" } ]"#)
        try await wait(1.5)
        XCTAssertEqual(stack, ["home", "askAge"])
    }
}
