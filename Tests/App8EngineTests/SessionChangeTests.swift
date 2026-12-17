//
//  SessionChangeTests.swift
//  App8EngineTests
//
//  An account change in two steps (host-integration.md, "Account change"): between
//  App8.endSession() and App8.startSession() nothing goes out with the old account's
//  credentials, except calls marked "session": "none".
//

import XCTest
@testable import App8Engine

/// A host that signs every call with its current token, as a host adds its credentials.
/// It keeps the old token until the test switches it, as a host does until its sign-in ends.
private final class TokenHost: App8DataSource, App8LiveSource, @unchecked Sendable {
    /// Tells this test's calls from late ones of earlier tests (their harnesses can still finish a call).
    let tag = String(UUID().uuidString.prefix(8))
    nonisolated(unsafe) var token = "old"
    /// While true, prepareRequest does not return: a call held in the host.
    nonisolated(unsafe) var holding = false
    nonisolated(unsafe) var prepared = 0
    nonisolated(unsafe) var subscriptions = 0

    func getApp() async throws -> Data { Data() }
    func getStyles() async throws -> [Data] { [] }
    func getComponents() async throws -> [Data] { [] }
    func getComponent(componentId: String) async throws -> Data { Data() }
    func getAsset(assetId: String?, assetName: String?) async throws -> Data? { nil }
    func getScreen(screenId: String) async throws -> Data { Data() }

    func prepareRequest(_ request: URLRequest) async throws -> URLRequest {
        prepared += 1
        while holding { try await Task.sleep(nanoseconds: 10_000_000) }
        var signed = request
        signed.setValue("Bearer \(token) \(tag)", forHTTPHeaderField: "Authorization")
        return signed
    }

    func subscribe(name: String, params: [String: Any]) -> AsyncThrowingStream<Data, Error> {
        subscriptions += 1
        return AsyncThrowingStream { _ in }
    }
}

@MainActor
final class SessionChangeTests: XCTestCase {

    private var harness: RenderHarness!
    private var host: TokenHost!
    private var root: CViewModel!

    override func setUp() async throws {
        HeldURLProtocol.reset()
        host = TokenHost()
        harness = RenderHarness(dataSource: host)
        harness.service.context.urlSession = HeldURLProtocol.session()
        harness.service.defineAppVariables(["done": VariableDefinition(type: .string, initialValue: "")])
        harness.service.operations.define(try JSONDecoder().decode([String: DSL.Model.Operation].self, from: Data("""
        { "list": { "url": "https://api.example.com/notes", "result": "{{response.body.items}}" },
          "save": { "method": "POST", "url": "https://api.example.com/save" },
          "signIn": { "method": "POST", "url": "https://api.example.com/sign-in", "session": "none" },
          "watch": { "live": true, "source": "notes" } }
        """.utf8)))
        try harness.render(#"{ "id": "root", "type": "view", "content": { "variables": { "notes": { "type": "object", "query": { "operation": "list" } } }, "layout": { "width": 390, "height": 844 } } }"#)
        root = try XCTUnwrap(harness.viewModel("root", as: CViewModel.self))
    }

    override func tearDown() {
        App8.startSession()
        root = nil
        harness = nil
        host = nil
        HeldURLProtocol.reset()
    }

    private func waitFor(_ what: String, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(3)
        while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertTrue(condition(), what)
    }
    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.3)) }
    private var query: [String: Any] { root.variableStore.getValue(name: "notes") as? [String: Any] ?? [:] }
    /// This test's calls (with or without the host's header, for sign-in).
    private var mine: [URLRequest] {
        HeldURLProtocol.sent.map(\.request).filter { ($0.value(forHTTPHeaderField: "Authorization") ?? "").hasSuffix(" \(host.tag)") }
    }
    private var tokens: [String] { mine.map { ($0.value(forHTTPHeaderField: "Authorization") ?? "").replacingOccurrences(of: " \(host.tag)", with: "") } }
    private var paths: [String] { mine.map { $0.url?.path ?? "" } }
    private var sentCount: Int { mine.count }
    private func run(_ json: String) throws { root.executeAction(try JSONDecoder().decode(DSL.Model.Action.self, from: Data(json.utf8))) }

    func testNothingGoesOutWithTheOldTokenAfterEndSession() throws {
        HeldURLProtocol.answer = (200, Data(#"{"items":[{"id":"a"}]}"#.utf8))
        waitFor("first load") { (self.query["data"] as? [Any])?.count == 1 }
        XCTAssertEqual(tokens, ["Bearer old"])

        App8.endSession()
        settle()
        XCTAssertEqual(query["status"] as? String, "loading", "the query on screen waits")
        XCTAssertTrue(query["data"] is NSNull || query["data"] == nil, "the old account's answer is gone")
        try run(#"{ "type": "runOperation", "operation": "save", "onSuccess": { "type": "updateVariable", "variableName": "done", "value": "saved" } }"#)
        try run(#"{ "type": "request", "method": "POST", "url": "https://api.example.com/note" }"#)
        settle()
        XCTAssertEqual(self.sentCount, 1, "nothing is sent between the two steps")

        host.token = "new"
        App8.startSession()
        waitFor("everything goes out") { self.sentCount == 4 }
        XCTAssertEqual(Array(tokens.dropFirst()), ["Bearer new", "Bearer new", "Bearer new"])
        XCTAssertEqual(Set(paths.dropFirst()), ["/notes", "/save", "/note"])
        waitFor("callbacks run in the new session") { self.harness.service.appVariableStore.getValue(name: "done") as? String == "saved" }
        waitFor("loaded again") { self.query["status"] as? String == "loaded" }
    }

    func testSignInWithSessionNoneGoesOutBetweenTheSteps() throws {
        waitFor("first load") { self.sentCount == 1 }
        App8.endSession()
        try run(#"{ "type": "request", "method": "POST", "url": "https://api.example.com/code", "session": "none" }"#)
        try run(#"{ "type": "runOperation", "operation": "signIn", "onSuccess": { "type": "updateVariable", "variableName": "done", "value": "signed in" } }"#)
        waitFor("both sent") { self.sentCount == 3 }
        XCTAssertEqual(Set(paths.dropFirst()), ["/code", "/sign-in"])
        waitFor("callback") { self.harness.service.appVariableStore.getValue(name: "done") as? String == "signed in" }
        XCTAssertEqual(query["status"] as? String, "loading", "the query still waits")
    }

    func testACallTheHostIsSigningWhenTheSessionEndsIsNotSent() throws {
        waitFor("first load") { self.sentCount == 1 }
        host.holding = true
        try run(#"{ "type": "runOperation", "operation": "save" }"#)
        try run(#"{ "type": "request", "method": "POST", "url": "https://api.example.com/note", "scope": "app" }"#)
        waitFor("in the host") { self.host.prepared == 3 }
        App8.endSession()
        host.holding = false
        settle()
        XCTAssertEqual(self.sentCount, 1, "signed with the old token: never sent")
    }

    func testClearPersistedDataIsBothSteps() {
        waitFor("first load") { self.sentCount == 1 }
        host.token = "new"
        App8.clearPersistedData()
        waitFor("loads again") { self.sentCount == 2 }
        XCTAssertEqual(tokens.last, "Bearer new")
    }

    func testALiveSourceSubscribesOnlyInTheNextSession() throws {
        let store = VariableStore(context: harness.service.context)
        try store.defineVariable(name: "live", definition: VariableDefinition(type: .object, initialValue: [String: Any]()))
        let definition = try JSONDecoder().decode(VariableQuery.self, from: Data(#"{ "operation": "watch" }"#.utf8))
        harness.service.queries.start(name: "live", definition: definition, store: store)
        waitFor("subscribed") { self.host.subscriptions == 1 }
        App8.endSession()
        settle()
        XCTAssertEqual(host.subscriptions, 1, "no subscription between the steps")
        App8.startSession()
        waitFor("subscribed again") { self.host.subscriptions == 2 }
        withExtendedLifetime(store) {}
    }
}
