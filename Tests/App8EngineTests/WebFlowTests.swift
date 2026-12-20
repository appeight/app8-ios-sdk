//
//  WebFlowTests.swift
//  App8EngineTests
//
//  `openURL` with `returnURL` (actions.md, "Web flow with a return").
//

import SafariServices
import XCTest
@testable import App8Engine

@MainActor
final class WebFlowTests: XCTestCase {

    private var harness: RenderHarness!
    private var root: CViewModel!
    private var shown: [UIViewController] = []

    override func setUp() async throws {
        shown = []
        WebFlow.presentForTests = { [weak self] in self?.shown.append($0) }
        harness = RenderHarness()
        harness.service.defineAppVariables([
            "outcome": VariableDefinition(type: .string, initialValue: ""),
            "pageURL": VariableDefinition(type: .string, initialValue: ""),
        ])
        try harness.render("""
        { "id": "root", "type": "view", "content": { "variables": { "x": { "type": "string", "initialValue": "screen" } }, "layout": { "width": 390, "height": 844 } } }
        """)
        root = try XCTUnwrap(harness.viewModel("root", as: CViewModel.self))
    }

    override func tearDown() async throws {
        harness.service.context.webFlow?.close(running: nil)
        WebFlow.presentForTests = nil
    }

    private var outcome: String { harness.service.appVariableStore.getValue(name: "outcome") as? String ?? "" }
    private var flow: WebFlow? { harness.service.context.webFlow }

    private func openFlow(url: String = "https://pay.example.com/start", returnURL: String = "https://example.com/paid") throws {
        let json = """
        { "type": "openURL", "url": "\(url)", "urlPresentation": "sheet", "returnURL": "\(returnURL)",
          "onReturn": { "type": "updateVariable", "variableName": "outcome", "value": "returned {{returned.query.receipt}} {{returned.url}}" },
          "onCancel": { "type": "updateVariable", "variableName": "outcome", "value": "cancelled" } }
        """
        root.executeAction(try JSONDecoder().decode(DSL.Model.Action.self, from: Data(json.utf8)))
    }

    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }

    func testTheReturnLinkMatchesOnlyAtABoundary() {
        let r = "https://example.com/paid"
        XCTAssertTrue(WebFlow.matches(r, returnURL: r))
        XCTAssertTrue(WebFlow.matches(r + "?receipt=1", returnURL: r))
        XCTAssertTrue(WebFlow.matches(r + "/done", returnURL: r))
        XCTAssertTrue(WebFlow.matches(r + "#x", returnURL: r))
        XCTAssertFalse(WebFlow.matches(r + "x", returnURL: r))
        XCTAssertFalse(WebFlow.matches("https://example.com/pai", returnURL: r))
        XCTAssertFalse(WebFlow.matches("https://evil.example/?https://example.com/paid", returnURL: r))
        XCTAssertTrue(WebFlow.matches("myapp://done?x=1", returnURL: "myapp://done?"))
        XCTAssertFalse(WebFlow.matches("anything", returnURL: ""))
    }

    func testTheReturnClosesTheFlowAndRunsOnReturnWithPlainValues() throws {
        try openFlow()
        let browser = try XCTUnwrap(shown.first as? SFSafariViewController)
        XCTAssertNotNil(browser)
        XCTAssertFalse(flow!.take(URL(string: "https://example.com/paidx?receipt=1")!), "not this flow's return")
        let link = URL(string: "https://example.com/paid?receipt=%7B%7Bx%7D%7D&receipt=R-2")!
        XCTAssertTrue(try XCTUnwrap(flow).take(link))
        settle()
        XCTAssertEqual(outcome, "returned R-2 https://example.com/paid?receipt=%7B%7Bx%7D%7D&receipt=R-2", "last value wins, text as it came")
        XCTAssertNil(flow, "closed")

        // A value that looks like an expression stays text.
        try harness.service.appVariableStore.setValue(name: "outcome", value: "")
        try openFlow()
        XCTAssertTrue(try XCTUnwrap(flow).take(URL(string: "https://example.com/paid?receipt=%7B%7Bx%7D%7D")!))
        settle()
        XCTAssertTrue(outcome.hasPrefix("returned {{x}} "), outcome)
    }

    func testOnlyTheOpenFlowTakesALink() throws {
        try openFlow()
        let first = try XCTUnwrap(flow)
        XCTAssertTrue(first.take(URL(string: "https://example.com/paid")!))
        XCTAssertFalse(first.take(URL(string: "https://example.com/paid")!), "a closed flow takes nothing")
        XCTAssertNil(flow)
    }

    func testClosingTheBrowserRunsOnCancel() throws {
        try openFlow()
        let browser = try XCTUnwrap(shown.first as? SFSafariViewController)
        flow!.safariViewControllerDidFinish(browser)
        settle()
        XCTAssertEqual(outcome, "cancelled")
        XCTAssertNil(flow)
    }

    func testAnEmptyURLShowsASpinnerUntilItHasAValue() throws {
        try openFlow(url: "{{pageURL}}")
        XCTAssertEqual(shown.count, 1)
        XCTAssertFalse(shown[0] is SFSafariViewController, "a spinner first")
        try harness.service.appVariableStore.setValue(name: "pageURL", value: "https://pay.example.com/s/42")
        let deadline = Date().addingTimeInterval(2)
        while shown.count < 2 && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertTrue(shown.last is SFSafariViewController, "the page once the URL is known")
        XCTAssertTrue(flow!.take(URL(string: "https://example.com/paid?receipt=9")!))
        settle()
        XCTAssertTrue(outcome.hasPrefix("returned 9 "))
    }

    func testABadURLOrEmptyReturnCancelsAtOnce() throws {
        try openFlow(url: "javascript:alert(1)")
        XCTAssertEqual(outcome, "cancelled")
        XCTAssertNil(flow)
        XCTAssertTrue(shown.isEmpty)
        try harness.service.appVariableStore.setValue(name: "outcome", value: "")
        try openFlow(returnURL: "")
        XCTAssertEqual(outcome, "cancelled")
    }

    func testASecondFlowCancelsItselfAndTheFirstStays() throws {
        try openFlow()
        let first = try XCTUnwrap(flow)
        try openFlow(url: "https://pay.example.com/other", returnURL: "https://example.com/other")
        XCTAssertEqual(outcome, "cancelled")
        XCTAssertTrue(flow === first)
        XCTAssertEqual(shown.count, 1)
    }

    func testTheSessionEndClosesTheFlowAndRunsNothing() throws {
        try openFlow()
        let opened = try XCTUnwrap(flow)
        App8.clearPersistedData()
        settle()
        XCTAssertNil(flow)
        XCTAssertFalse(opened.take(URL(string: "https://example.com/paid")!))
        XCTAssertEqual(outcome, "")
    }
}
