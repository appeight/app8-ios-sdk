//
//  OperationTests.swift
//  App8EngineTests
//
//  Operations, query variables, their actions and the collections that show
//  them (operations.md), against a stub API.
//

import XCTest
@testable import App8Engine

private final class OpenDataSource: App8DataSource, @unchecked Sendable {
    func getApp() async throws -> Data { Data() }
    func getStyles() async throws -> [Data] { [] }
    func getComponents() async throws -> [Data] { [] }
    func getComponent(componentId: String) async throws -> Data { Data() }
    func getAsset(assetId: String?, assetName: String?) async throws -> Data? { nil }
    func getScreen(screenId: String) async throws -> Data { Data() }
}

@MainActor
final class OperationTests: XCTestCase {

    private var harness: RenderHarness!
    private var root: CViewModel!
    private var list: CCollectionViewModel!

    private static let operations = """
    {
      "listMembers": {
        "method": "POST", "url": "{{apiBase}}/members",
        "body": { "team": "{{params.team}}", "cursor": "{{page.cursor}}", "limit": "{{page.size}}", "page": "{{page.index}}" },
        "result": "{{response.body.items}}",
        "paging": { "size": 2, "next": "{{response.body.cursor}}" }
      },
      "mute": { "method": "POST", "url": "{{apiBase}}/mute", "body": { "id": "{{params.id}}" }, "result": "{{response.body.state}}" }
    }
    """

    override func setUp() async throws {
        StubURLProtocol.sent = []
        StubURLProtocol.sentBodies = []
        StubURLProtocol.handler = Self.pages
    }

    override func tearDown() { StubURLProtocol.handler = nil; super.tearDown() }

    /// Two pages; the second repeats the last item of the first, as a list that moved between calls does.
    private static let pages: (URLRequest) -> (Int, [String: String], Data) = { request in
        let body = OperationTests.body(request)
        let team = body["team"] as? String ?? "?"
        switch body["cursor"] as? String {
        case nil: return (200, [:], Data(#"{"items":[{"id":"\#(team)1"},{"id":"\#(team)2"}],"cursor":"c2"}"#.utf8))
        case "c2": return (200, [:], Data(#"{"items":[{"id":"\#(team)2"},{"id":"\#(team)3"}],"cursor":null}"#.utf8))
        default: return (400, [:], Data())
        }
    }

    private static let failing: (URLRequest) -> (Int, [String: String], Data) = { _ in (500, [:], Data()) }

    /// Three pages of two items, `p<page>-<n>`.
    private static let threePages: (URLRequest) -> (Int, [String: String], Data) = { _ in
        let cursor = OperationTests.body(URLRequest(url: URL(string: "https://x")!))["cursor"] as? String
        let page = cursor.map { Int($0.dropFirst()) ?? 0 } ?? 0
        let next = page < 2 ? #""c\#(page + 1)""# : "null"
        return (200, [:], Data(#"{"items":[{"id":"p\#(page)-0","muted":false},{"id":"p\#(page)-1","muted":false}],"cursor":\#(next)}"#.utf8))
    }

    nonisolated private static func body(_ request: URLRequest) -> [String: Any] {
        let data = StubURLProtocol.sentBodies.last.flatMap { $0 } ?? Data()
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    /// The short list asks for more by itself only with `paging`.
    private func render(load: String = "auto", errorState: Bool = true, paging: Bool = false, debounce: Double? = nil, queryExtra: String = "") throws {
        harness = RenderHarness(dataSource: OpenDataSource())
        harness.service.context.urlSession = StubURLProtocol.session()
        harness.service.operations.define(try JSONDecoder().decode([String: DSL.Model.Operation].self, from: Data(Self.operations.utf8)))
        harness.service.defineAppVariables(["apiBase": VariableDefinition(type: .string, initialValue: "https://api.example.com")])
        let state = { (text: String) in #"{ "type": "label", "id": "\#(text)", "content": { "properties": { "text": "\#(text)" } } }"# }
        try harness.render("""
        { "id": "root", "type": "view", "content": {
            "variables": {
              "team": { "type": "string", "initialValue": "a" },
              "outcome": { "type": "string", "initialValue": "" },
              "members": { "type": "object", "query": { "operation": "listMembers", "params": { "team": "{{team}}" }, "load": "\(load)"\(debounce.map { ", \"debounce\": \($0)" } ?? "")\(queryExtra) } }
            },
            "layout": { "width": 390, "height": 844 },
            "children": [ { "id": "list", "type": "collection", "content": {
              "properties": { "query": "members", "pullToRefresh": true, "pagination": { "enabled": \(paging), "screens": 1 } },
              "layout": { "type": "vertical", "leading": 0, "trailing": 0, "top": 0, "bottom": 0 },
              "template": { "type": "label", "id": "row", "content": { "properties": { "text": "{{item.id}}" } } },
              "loadingState": \(state("loading")), "emptyState": \(state("empty"))\(errorState ? ", \"errorState\": " + state("failed") : "")
            } } ]
        } }
        """)
        root = try XCTUnwrap(harness.viewModel("root", as: CViewModel.self))
        list = try XCTUnwrap(harness.viewModel("root.list", as: CCollectionViewModel.self))
    }

    private func run(_ json: String) throws {
        root.executeAction(try JSONDecoder().decode(DSL.Model.Action.self, from: Data(json.utf8)))
    }

    private func waitFor(_ what: String, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(3)
        while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertTrue(condition(), what)
    }

    private var query: [String: Any] { root.variableStore.getValue(name: "members") as? [String: Any] ?? [:] }
    private var status: String? { query["status"] as? String }
    private func ids() -> [String] { (query["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String } }
    private func shown() -> [String] { list.currentSections.flatMap { $0.items.compactMap { ($0.data.value as? [String: Any])?["id"] as? String } } }

    func testLoadsTheFirstPageAndFeedsTheList() throws {
        try render()
        XCTAssertEqual(status, "loading")
        XCTAssertEqual(query["isLoading"] as? Bool, true)
        waitFor("loaded") { status == "loaded" }
        XCTAssertEqual(shown(), ["a1", "a2"])
        XCTAssertEqual(query["hasMore"] as? Bool, true)
        let sent = Self.body(try XCTUnwrap(StubURLProtocol.sent.first))
        XCTAssertEqual(sent["limit"] as? Int, 2)
        XCTAssertEqual(sent["page"] as? Int, 0)
        XCTAssertTrue(sent["cursor"] is NSNull, "a first page has no cursor, not the expression's text")
    }

    /// operations.md, "Pages": three pages in order, a change of an item on page 2 shows in the
    /// page and in `data`, a refresh starts again with one page.
    func testPagesComeInOrderFollowItemChangesAndARefreshStartsWithOne() throws {
        StubURLProtocol.handler = Self.threePages
        try render()
        XCTAssertEqual((query["pages"] as? [Any])?.count, 0, "no pages before the first answer")
        defer { StubURLProtocol.handler = Self.pages }
        waitFor("loaded") { status == "loaded" }
        try run(#"{ "type": "loadMore", "variableName": "members" }"#)
        waitFor("page 2") { (query["pages"] as? [Any])?.count == 2 }
        try run(#"{ "type": "loadMore", "variableName": "members" }"#)
        waitFor("page 3") { (query["pages"] as? [Any])?.count == 3 }
        func pages() -> [[String: Any]] { query["pages"] as? [[String: Any]] ?? [] }
        func pageIds() -> [[String]] { pages().map { ($0["items"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String } } }
        XCTAssertEqual(pageIds(), [["p0-0", "p0-1"], ["p1-0", "p1-1"], ["p2-0", "p2-1"]])
        XCTAssertEqual(pages().map { $0["index"] as? Int }, [0, 1, 2])
        XCTAssertEqual(pages().map { $0["isLast"] as? Bool }, [false, false, true])
        XCTAssertEqual(ids(), ["p0-0", "p0-1", "p1-0", "p1-1", "p2-0", "p2-1"], "data joins the pages")

        try run(#"{ "type": "patchArrayItem", "variableName": "members", "matchBy": "id", "value": "p1-1", "set": { "muted": true } }"#)
        let page2 = try XCTUnwrap(pages().dropFirst().first?["items"] as? [[String: Any]])
        XCTAssertEqual(page2.last?["muted"] as? Bool, true, "the change shows on its page")
        let data = try XCTUnwrap(query["data"] as? [[String: Any]])
        XCTAssertEqual(data.first { $0["id"] as? String == "p1-1" }?["muted"] as? Bool, true, "and in data")
        try run(#"{ "type": "removeArrayItem", "variableName": "members", "matchBy": "id", "value": "p1-0" }"#)
        try run(#"{ "type": "appendToArray", "variableName": "members", "value": { "id": "local", "muted": false } }"#)
        XCTAssertEqual(pageIds(), [["p0-0", "p0-1"], ["p1-1"], ["p2-0", "p2-1", "local"]])

        try run(#"{ "type": "reloadQuery", "variableName": "members" }"#)
        waitFor("refreshed") { pages().count == 1 && query["isRefreshing"] as? Bool == false }
        XCTAssertEqual(pageIds(), [["p0-0", "p0-1"]])
        XCTAssertEqual(pages().first?["isLast"] as? Bool, false)
        XCTAssertEqual(ids(), ["p0-0", "p0-1"])
    }

    /// operations.md, "Query callbacks": they run once the variable holds the answer, with
    /// `result`, `isFirst` and `reason`; a reload from them is refused; a dropped answer runs nothing.
    func testQueryCallbacksRunAfterTheAnswerAndAReloadFromThemIsRefused() throws {
        try render(queryExtra: #"""
        , "onSuccess": [
            { "type": "updateVariable", "variableName": "outcome", "value": "{{outcome}}|{{reason}}:{{isFirst}}:{{length(result)}}:{{length(members.data)}}" },
            { "type": "reloadQuery", "variableName": "members" } ],
          "onError": { "type": "updateVariable", "variableName": "outcome", "value": "{{outcome}}|error:{{reason}}:{{response.status}}" }
        """#)
        func outcome() -> String { root.variableStore.getValue(name: "outcome") as? String ?? "" }
        waitFor("first answer") { !outcome().isEmpty }
        XCTAssertEqual(outcome(), "|load:true:2:2", "the variable holds the answer when onSuccess runs")
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(StubURLProtocol.sent.count, 1, "the reload from onSuccess sent nothing")

        try run(#"{ "type": "loadMore", "variableName": "members" }"#)
        waitFor("page") { outcome().contains("page") }
        XCTAssertEqual(outcome(), "|load:true:2:2|page:false:2:3")

        try root.variableStore.setValue(name: "team", value: "b")
        waitFor("params") { outcome().contains("params") }
        XCTAssertEqual(outcome(), "|load:true:2:2|page:false:2:3|params:false:2:2")

        StubURLProtocol.handler = Self.failing
        defer { StubURLProtocol.handler = Self.pages }
        try run(#"{ "type": "reloadQuery", "variableName": "members" }"#)
        waitFor("error") { outcome().contains("error") }
        XCTAssertTrue(outcome().hasSuffix("|error:refresh:500"), outcome())
    }

    func testLoadMoreAppendsOnceAndSkipsRepeatedItems() throws {
        try render(paging: true)
        waitFor("loaded") { status == "loaded" }
        list.handleLoadMore(); list.handleLoadMore()
        waitFor("second page") { ids().count == 3 }
        XCTAssertEqual(shown(), ["a1", "a2", "a3"])
        XCTAssertEqual(query["hasMore"] as? Bool, false)
        list.handleLoadMore()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(StubURLProtocol.sent.count, 2)
    }

    /// A page shorter than the list leaves nothing to scroll, so the next page is asked for at once. A failed one is not asked for again.
    func testAShortFirstPageLoadsTheNextOne() throws {
        StubURLProtocol.handler = { request in
            Self.body(request)["cursor"] is String ? (500, [:], Data()) : Self.pages(request)
        }
        try render(paging: true)
        waitFor("second page asked for") { StubURLProtocol.sent.count == 2 }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(StubURLProtocol.sent.count, 2)
        XCTAssertEqual(shown(), ["a1", "a2"])
    }

    /// `debounce`: changes wait; the last one counts; nothing changes until the call.
    func testDebouncedParamsLoadOnceWithTheLastValue() throws {
        try render(debounce: 0.3)
        waitFor("first load (not debounced)") { status == "loaded" }
        let calls = StubURLProtocol.sent.count
        for team in ["b", "c", "d"] {
            try run(#"{ "type": "updateVariable", "variableName": "team", "value": "\#(team)" }"#)
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertEqual(status, "loaded", "isLoading starts with the call, not with the change")
        XCTAssertEqual(ids(), ["a1", "a2"], "the old data stays while it waits")
        XCTAssertEqual(StubURLProtocol.sent.count, calls)
        waitFor("loaded the last value") { ids() == ["d1", "d2"] }
        XCTAssertEqual(StubURLProtocol.sent.count, calls + 1, "one call for the three changes")

        // Back to the loaded value before the wait ends: no call.
        try run(#"{ "type": "updateVariable", "variableName": "team", "value": "e" }"#)
        try run(#"{ "type": "updateVariable", "variableName": "team", "value": "d" }"#)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(StubURLProtocol.sent.count, calls + 1)
    }

    func testChangedParamsStartOverAndDropTheOldAnswer() throws {
        StubURLProtocol.handler = { request in
            let team = Self.body(request)["team"] as? String
            if team == "a" { Thread.sleep(forTimeInterval: 0.2) }
            return Self.pages(request)
        }
        try render()
        try run(#"{ "type": "updateVariable", "variableName": "team", "value": "b" }"#)
        XCTAssertEqual(status, "loading")
        waitFor("loaded") { status == "loaded" }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(shown(), ["b1", "b2"])
    }

    func testFailureShowsTheErrorStateAndAFailedRefreshKeepsTheItems() throws {
        StubURLProtocol.handler = { _ in (500, [:], Data(#"{"message":"down"}"#.utf8)) }
        try render()
        var failed = false
        let seen = list.error.sink { failed = $0 != nil }
        waitFor("failed") { status == "failed" }
        XCTAssertTrue(failed)
        XCTAssertEqual((query["error"] as? [String: Any])?["status"] as? Int, 500)

        StubURLProtocol.handler = Self.pages
        try run(#"{ "type": "reloadQuery", "variableName": "members" }"#)
        waitFor("loaded") { status == "loaded" }
        XCTAssertFalse(failed)

        StubURLProtocol.handler = { _ in (500, [:], Data()) }
        var ended = false
        list.handleRefresh { ended = true }
        XCTAssertEqual(query["isRefreshing"] as? Bool, true)
        XCTAssertEqual(shown(), ["a1", "a2"], "a refresh keeps the list")
        waitFor("refresh ended") { ended }
        XCTAssertEqual(status, "loaded")
        XCTAssertEqual(shown(), ["a1", "a2"])
        XCTAssertEqual(query["isRefreshing"] as? Bool, false)
        seen.cancel()
    }

    func testEmptyStateWaitsForTheAnswer() throws {
        StubURLProtocol.handler = { _ in (200, [:], Data(#"{"items":[],"cursor":null}"#.utf8)) }
        try render()
        var empty: [Bool] = []
        let seen = list.isEmpty.sink { empty.append($0) }
        XCTAssertEqual(empty.last, false, "nothing to say while loading")
        waitFor("loaded") { status == "loaded" }
        XCTAssertEqual(empty.last, true)
        seen.cancel()
    }

    func testFailureWithoutAnErrorStateShowsTheEmptyState() throws {
        StubURLProtocol.handler = { _ in (500, [:], Data()) }
        try render(errorState: false)
        var empty = false
        let seen = list.isEmpty.sink { empty = $0 }
        waitFor("failed") { status == "failed" }
        XCTAssertTrue(empty)
        seen.cancel()
    }

    func testManualQueryWaitsForReload() throws {
        try render(load: "manual")
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(status, "idle")
        XCTAssertTrue(StubURLProtocol.sent.isEmpty)
        try run(#"{ "type": "reloadQuery", "variableName": "members" }"#)
        waitFor("loaded") { status == "loaded" }
    }

    func testRunOperationThenPatchChangesOneItemAndKeepsTheStatus() throws {
        try render()
        waitFor("loaded") { status == "loaded" }
        StubURLProtocol.handler = { _ in (200, [:], Data(#"{"state":{"muted":true}}"#.utf8)) }
        try run("""
        { "type": "runOperation", "operation": "mute", "params": { "id": "a2" },
          "onSuccess": [
            { "type": "patchArrayItem", "variableName": "members", "matchBy": "id", "value": "a2", "set": { "muted": "{{result.muted}}" } },
            { "type": "updateVariable", "variableName": "outcome", "value": "s{{response.status}}" } ] }
        """)
        waitFor("done") { root.variableStore.getValue(name: "outcome").map { "\($0)" } == "s200" }
        let items = try XCTUnwrap(query["data"] as? [[String: Any]])
        XCTAssertNil(items[0]["muted"])
        XCTAssertEqual(items[1]["muted"] as? Bool, true)
        XCTAssertEqual(items[1]["id"] as? String, "a2")
        XCTAssertEqual(query["hasMore"] as? Bool, true)
        try run(#"{ "type": "removeArrayItem", "variableName": "members", "matchBy": "id", "value": "a1" }"#)
        XCTAssertEqual(shown(), ["a2"])
        XCTAssertEqual(status, "loaded")
    }

    func testUnknownOperationRunsOnError() throws {
        try render()
        try run(#"{ "type": "runOperation", "operation": "nope", "onError": { "type": "updateVariable", "variableName": "outcome", "value": "e{{response.status}}" } }"#)
        waitFor("error ran") { root.variableStore.getValue(name: "outcome") as? String == "e0" }
    }
}
