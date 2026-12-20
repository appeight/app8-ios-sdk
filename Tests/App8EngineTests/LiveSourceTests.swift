//
//  LiveSourceTests.swift
//  App8EngineTests
//
//  Live sources (operations.md, "Live sources"): a query of a `live` operation
//  follows the values the host pushes, subscribes again when its params change,
//  and unsubscribes when its scope goes or the session ends.
//

import XCTest
@testable import App8Engine

/// A live source the test drives: one continuation per subscription.
private final class DrivenLiveSource: App8DataSource, App8LiveSource, @unchecked Sendable {
    struct Subscription {
        let name: String
        let params: [String: Any]
        let continuation: AsyncThrowingStream<Data, Error>.Continuation
    }
    var subscriptions: [Subscription] = []
    var ended = 0

    func getApp() async throws -> Data { Data() }
    func getStyles() async throws -> [Data] { [] }
    func getComponents() async throws -> [Data] { [] }
    func getComponent(componentId: String) async throws -> Data { Data() }
    func getAsset(assetId: String?, assetName: String?) async throws -> Data? { nil }
    func getScreen(screenId: String) async throws -> Data { Data() }

    func subscribe(name: String, params: [String: Any]) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            continuation.onTermination = { [weak self] _ in DispatchQueue.main.async { self?.ended += 1 } }
            subscriptions.append(Subscription(name: name, params: params, continuation: continuation))
        }
    }

    func send(_ json: String, to index: Int = -1) {
        let s = index < 0 ? subscriptions[subscriptions.count + index] : subscriptions[index]
        s.continuation.yield(Data(json.utf8))
    }
}

private struct HostFailure: Error {}

@MainActor
final class LiveSourceTests: XCTestCase {

    private var harness: RenderHarness!
    private var source: DrivenLiveSource!
    private var root: CViewModel!

    private static let operations = """
    { "watchNotes": { "live": true, "source": "notes", "params": { "folder": "{{params.folder}}", "fixed": 1 }, "result": "{{response.body.items}}" },
      "plain": { "method": "GET", "url": "https://api.example.com/x" } }
    """

    override func setUp() async throws {
        source = DrivenLiveSource()
        harness = RenderHarness(dataSource: source)
        harness.service.operations.define(try JSONDecoder().decode([String: DSL.Model.Operation].self, from: Data(Self.operations.utf8)))
        harness.service.defineAppVariables(["outcome": VariableDefinition(type: .string, initialValue: "")])
        try harness.render("""
        { "id": "root", "type": "view", "content": {
            "variables": {
              "folder": { "type": "string", "initialValue": "home" },
              "notes": { "type": "object", "query": { "operation": "watchNotes", "params": { "folder": "{{folder}}" } } }
            },
            "layout": { "width": 390, "height": 844 } } }
        """)
        root = try XCTUnwrap(harness.viewModel("root", as: CViewModel.self))
    }

    private func waitFor(_ what: String, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(3)
        while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertTrue(condition(), what)
    }

    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.15)) }
    private var query: [String: Any] { root.variableStore.getValue(name: "notes") as? [String: Any] ?? [:] }
    private func titles() -> [String] { (query["data"] as? [[String: Any]] ?? []).compactMap { $0["title"] as? String } }

    func testAQueryFollowsEveryValueAndValuesArePlainData() throws {
        XCTAssertEqual(query["status"] as? String, "loading")
        waitFor("subscribed") { source.subscriptions.count == 1 }
        XCTAssertEqual(source.subscriptions[0].name, "notes")
        XCTAssertEqual(source.subscriptions[0].params["folder"] as? String, "home")
        XCTAssertEqual(source.subscriptions[0].params["fixed"] as? Int, 1)
        source.send(#"{"items":[{"id":"1","title":"Groceries"}]}"#)
        waitFor("first value") { titles() == ["Groceries"] }
        XCTAssertEqual(query["status"] as? String, "loaded")
        XCTAssertEqual(query["hasMore"] as? Bool, false)
        source.send(#"{"items":[{"id":"1","title":"Groceries"},{"id":"2","title":"{{folder}}"}]}"#)
        waitFor("second value") { titles().count == 2 }
        XCTAssertEqual(titles(), ["Groceries", "{{folder}}"], "a value is never evaluated")
    }

    func testAnErrorFailsTheFirstLoadAndKeepsDataAfterIt() throws {
        waitFor("subscribed") { source.subscriptions.count == 1 }
        source.send(#"{"items":[{"id":"1","title":"Groceries"}]}"#)
        waitFor("value") { titles() == ["Groceries"] }
        source.subscriptions[0].continuation.finish(throwing: HostFailure())
        waitFor("error") { !(query["error"] is NSNull) && query["error"] != nil }
        XCTAssertEqual(titles(), ["Groceries"], "data stays")

        try root.variableStore.setValue(name: "folder", value: "work")
        waitFor("resubscribed") { source.subscriptions.count == 2 }
        source.subscriptions[1].continuation.finish(throwing: HostFailure())
        waitFor("failed") { query["status"] as? String == "failed" }
    }

    func testChangedParamsEndTheOldSubscriptionAndStartANewOne() throws {
        waitFor("subscribed") { source.subscriptions.count == 1 }
        source.send(#"{"items":[{"id":"1","title":"Home note"}]}"#)
        waitFor("value") { titles() == ["Home note"] }
        try root.variableStore.setValue(name: "folder", value: "work")
        waitFor("resubscribed") { source.subscriptions.count == 2 }
        XCTAssertEqual(source.subscriptions[1].params["folder"] as? String, "work")
        XCTAssertEqual(query["status"] as? String, "loading", "changed params start over")
        source.send(#"{"items":[{"id":"9","title":"Late home note"}]}"#, to: 0)
        settle()
        XCTAssertEqual(titles(), [], "the old subscription writes nothing")
        source.send(#"{"items":[{"id":"2","title":"Work note"}]}"#)
        waitFor("new value") { titles() == ["Work note"] }
    }

    func testTheSubscriptionEndsWithItsScope() throws {
        var store: VariableStore? = VariableStore(context: harness.service.context)
        try store!.defineVariable(name: "own", definition: VariableDefinition(type: .object, initialValue: [String: Any]()))
        let definition = try JSONDecoder().decode(VariableQuery.self, from: Data(#"{ "operation": "watchNotes", "params": { "folder": "x" } }"#.utf8))
        harness.service.queries.start(name: "own", definition: definition, store: store!)
        waitFor("subscribed") { source.subscriptions.count == 2 }
        let before = source.ended
        store = nil
        waitFor("unsubscribed") { source.ended == before + 1 }
    }

    func testTheSessionEndUnsubscribesAndNothingIsWrittenAfterIt() throws {
        waitFor("subscribed") { source.subscriptions.count == 1 }
        App8.clearPersistedData()
        waitFor("unsubscribed") { source.ended == 1 }
        source.send(#"{"items":[{"id":"1","title":"Previous account"}]}"#, to: 0)
        settle()
        XCTAssertEqual(titles(), [])
        waitFor("subscribed again for the next account") { source.subscriptions.count == 2 }
        source.send(#"{"items":[{"id":"2","title":"Next account"}]}"#)
        waitFor("next account's value") { titles() == ["Next account"] }
    }

    func testRunOperationOnALiveOperationFails() throws {
        root.executeAction(try JSONDecoder().decode(DSL.Model.Action.self, from: Data(#"{ "type": "runOperation", "operation": "watchNotes", "onError": { "type": "updateVariable", "variableName": "outcome", "value": "status {{response.status}}" } }"#.utf8)))
        waitFor("failed") { harness.service.appVariableStore.getValue(name: "outcome") as? String == "status 0" }
    }

    func testWithoutAHostSourceTheQueryFails() throws {
        let other = RenderHarness()
        other.service.operations.define(try JSONDecoder().decode([String: DSL.Model.Operation].self, from: Data(Self.operations.utf8)))
        try other.render(#"{ "id": "r", "type": "view", "content": { "variables": { "notes": { "type": "object", "query": { "operation": "watchNotes" } } } } }"#)
        let vm = try XCTUnwrap(other.viewModel("r", as: CViewModel.self))
        waitFor("failed") { (vm.variableStore.getValue(name: "notes") as? [String: Any])?["status"] as? String == "failed" }
    }
}
