//
//  Batch3Tests.swift
//  App8EngineTests
//
//  0.7.27, third batch: copyToClipboard, share, wait, cutouts, shimmer target,
//  countUp, flatMap.
//

import XCTest
@testable import App8Engine

@MainActor
final class Batch3Tests: XCTestCase {

    private var harness: RenderHarness!
    private var root: CViewModel!

    override func setUp() async throws {
        harness = RenderHarness()
        try harness.render("""
        {
            "id": "root", "type": "view",
            "content": {
                "variables": {
                    "code": { "type": "string", "initialValue": "TASK-42" },
                    "count": { "type": "number", "initialValue": 7 },
                    "copied": { "type": "boolean", "initialValue": false },
                    "log": { "type": "array", "initialValue": [] }
                },
                "layout": { "width": 390, "height": 844 }
            }
        }
        """)
        root = try XCTUnwrap(harness.viewModel("root", as: CViewModel.self))
    }

    private func run(_ json: String) throws {
        root.executeAction(try JSONDecoder().decode(DSL.Model.Action.self, from: Data(json.utf8)))
    }

    private func value(_ name: String) -> Any? { root.variableStore.getValue(name: name) }

    // MARK: - copyToClipboard

    func testCopyToClipboardCopiesTheResolvedText() throws {
        var copied: [String] = []
        let system = SystemActions.writeClipboard
        SystemActions.writeClipboard = { copied.append($0) }
        defer { SystemActions.writeClipboard = system }
        try run(#"{ "type": "copyToClipboard", "value": "{{code}}" }"#)
        try run(#"{ "type": "copyToClipboard", "value": "{{count}}" }"#)
        try run(#"{ "type": "copyToClipboard", "value": "" }"#)
        XCTAssertEqual(copied, ["TASK-42", "7"], "an empty value copies nothing")
    }

    func testClipboardTextOfValues() {
        XCTAssertEqual(SystemActions.clipboardText(2.5), "2.5")
        XCTAssertEqual(SystemActions.clipboardText(true), "true")
        XCTAssertNil(SystemActions.clipboardText(nil))
        XCTAssertNil(SystemActions.clipboardText(["a"]))
    }

    // MARK: - share

    func testShareItemsResolveAndDropEmptyOnes() throws {
        let items = SystemActions.shareItems([
            ["url": "https://example.com/invite/1"], ["text": ""], ["text": "Join the list"], ["image": "cover"], ["other": 1],
        ])
        XCTAssertEqual(items, [.url(URL(string: "https://example.com/invite/1")!), .text("Join the list"), .image("cover")])
        XCTAssertEqual(SystemActions.shareItems("x"), [])
    }

    func testShareDecodesWithItsCallbacks() throws {
        let action = try JSONDecoder().decode(DSL.Model.Action.self, from: Data(#"""
        { "type": "share", "items": [{ "url": "{{code}}" }], "onSuccess": { "type": "updateVariable", "variableName": "copied", "value": true }, "onCancel": [] }
        """#.utf8))
        XCTAssertEqual(action.type, .share)
        XCTAssertEqual(action.onSuccess?.actions.count, 1)
        XCTAssertEqual(action.onCancel?.actions.count, 0)
    }

    // MARK: - wait

    func testWaitRunsThenAfterTheDelayAndTheListGoesOn() throws {
        try run(#"""
        { "type": "wait", "seconds": 0.2, "then": [{ "type": "appendToArray", "variableName": "log", "value": "later" }] }
        """#)
        try run(#"{ "type": "appendToArray", "variableName": "log", "value": "now" }"#)
        XCTAssertEqual(value("log") as? [String], ["now"])
        harness.drain(0.1)
        XCTAssertEqual(value("log") as? [String], ["now"])
        harness.drain(0.3)
        XCTAssertEqual(value("log") as? [String], ["now", "later"])
    }

    func testWaitWithTheSameIdStartsAgain() throws {
        let wait = #"""
        { "type": "wait", "seconds": 0.3, "id": "copied", "then": [{ "type": "appendToArray", "variableName": "log", "value": "hide" }] }
        """#
        try run(wait)
        harness.drain(0.2)
        try run(wait)
        harness.drain(0.2)
        XCTAssertEqual(value("log") as? [String], [], "the first wait was stopped by the second")
        harness.drain(0.3)
        XCTAssertEqual(value("log") as? [String], ["hide"], "only the second one ran")
    }

    func testWaitSecondsTakesAnExpressionAndClampsNegative() {
        XCTAssertEqual(SystemActions.seconds(-1), 0)
        XCTAssertEqual(SystemActions.seconds("1.5"), 1.5)
        XCTAssertEqual(SystemActions.seconds(nil), 0)
    }

    func testWaitEndsWithItsScreen() throws {
        var ran = false
        do {
            let screen = NSObject()
            WaitTimers.start(id: "gone", screen: screen, seconds: 0.1) { ran = true }
        }
        harness.drain(0.3)
        XCTAssertFalse(ran, "the screen closed before the delay was over")
    }
}
