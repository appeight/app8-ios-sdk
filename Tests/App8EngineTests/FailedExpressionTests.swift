import XCTest
@testable import App8Engine

/// variables.md, Expressions that fail: "{{" never reaches the screen.
@MainActor
final class FailedExpressionTests: XCTestCase {

    func testAnInitialValueThatFailsStartsAtTheTypesEmptyValue() throws {
        let store = VariableStore()
        try store.defineVariables([
            "note": VariableDefinition(type: .string, initialValue: "{{me.data && me.data.note ? me.data.note : ''}}"),
            "count": VariableDefinition(type: .number, initialValue: "{{me.count}}"),
            "profile": VariableDefinition(type: .object, initialValue: "{{me}}"),
        ])
        XCTAssertEqual(store.getValue(name: "note") as? String, "")
        XCTAssertEqual((store.getValue(name: "count") as? NSNumber)?.doubleValue, 0)
        XCTAssertNil(store.getValue(name: "profile"))
    }

    func testAnActionValueThatFailsWritesNothingAndAMissingNameInATextIsEmpty() throws {
        let store = VariableStore()
        try store.defineVariable(name: "kept", definition: VariableDefinition(type: .string, initialValue: "before"))
        let run = { (json: String) in
            let action = try JSONDecoder().decode(DSL.Model.Action.self, from: Data(json.utf8))
            try? VariableActionHandler().execute(action: action, store: store, context: VariableContext(store: store))
        }
        try run(#"{ "type": "updateVariable", "variableName": "kept", "value": "{{me.data.note}}" }"#)
        XCTAssertEqual(store.getValue(name: "kept") as? String, "before")
        try run(#"{ "type": "updateVariable", "variableName": "kept", "value": "Note: {{me.data.note}}." }"#)
        XCTAssertEqual(store.getValue(name: "kept") as? String, "Note: .")
    }
}
