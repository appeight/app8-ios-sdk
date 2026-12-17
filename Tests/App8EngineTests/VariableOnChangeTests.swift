import XCTest
@testable import App8Engine

/// A variable's `onChange` (variables.md, "On change", 0.7.27).
@MainActor
final class VariableOnChangeTests: XCTestCase {
    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }

    func testRunsOnChangeWithOldAndNewValueNotOnItsOwnWriteNorOnAnEqualValue() throws {
        let harness = RenderHarness()
        try harness.render("""
        { "id": "root", "type": "view", "content": {
          "variables": {
            "log": { "type": "string", "initialValue": "" },
            "count": { "type": "number", "initialValue": 0, "onChange": [
              { "type": "updateVariable", "variableName": "log", "value": "{{log}}{{oldValue}}>{{value}};" },
              { "type": "updateVariable", "variableName": "count", "value": "{{value * 10}}" } ] } },
          "layout": { "width": 390, "height": 400 }, "children": [] } }
        """)
        let store = try XCTUnwrap(harness.viewModel("root", as: CViewModel.self)).variableStore
        settle()
        XCTAssertEqual(store.getValue(name: "log") as? String, "", "not for the initial value")
        try store.setValue(name: "count", value: 1)
        settle()
        XCTAssertEqual(store.getValue(name: "log") as? String, "0>1;")
        XCTAssertEqual((store.getValue(name: "count") as? NSNumber)?.doubleValue, 10, "its own write ran, without running it again")
        try store.setValue(name: "count", value: 10)
        settle()
        XCTAssertEqual(store.getValue(name: "log") as? String, "0>1;", "an equal value is no change")
        try store.setValue(name: "count", value: 2)
        settle()
        XCTAssertEqual(store.getValue(name: "log") as? String, "0>1;10>2;")
    }

    func testOnChangeDecodesOneActionOrAList() throws {
        let one = try JSONDecoder().decode(VariableDefinition.self, from: Data(#"{ "type": "number", "onChange": { "type": "haptic" } }"#.utf8))
        XCTAssertEqual(one.onChange?.count, 1)
        let none = try JSONDecoder().decode(VariableDefinition.self, from: Data(#"{ "type": "number" }"#.utf8))
        XCTAssertNil(none.onChange)
    }
}
