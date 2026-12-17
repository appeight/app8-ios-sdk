import XCTest
import UIKit
@testable import App8Engine

/// `alertActions` entries from a list and the bare-object form (actions.md, 0.7.27).
@MainActor
final class AlertListTests: XCTestCase {
    private func decode(_ json: String) throws -> DSL.Model.Action {
        try JSONDecoder().decode(DSL.Model.Action.self, from: Data(json.utf8))
    }

    private func viewModel() throws -> CViewModel {
        let harness = RenderHarness()
        try harness.render("""
        { "id": "root", "type": "view", "content": {
          "variables": { "phones": { "type": "array", "initialValue": ["+1 555 0100", "+1 555 0199"] }, "picked": { "type": "string", "initialValue": "" } },
          "layout": { "width": 390, "height": 400 }, "children": [] } }
        """)
        retained = harness
        return try XCTUnwrap(harness.viewModel("root", as: CViewModel.self))
    }
    private var retained: RenderHarness?

    func testAnEntryWithDataMakesOneButtonPerElementBesideFixedOnes() throws {
        let action = try decode("""
        { "type": "showAlert", "alertTitle": "Call", "alertActions": [
          { "data": "{{phones}}", "title": "{{index + 1}}. {{item}}", "action": { "type": "updateVariable", "variableName": "picked", "value": "{{item}}" } },
          { "title": "Cancel", "style": "cancel" } ] }
        """)
        let vm = try viewModel()
        let ctx = vm.getVariableContext()
        let buttons = AlertButtons.make(action.alertActions?.items ?? [], context: ctx) { vm.resolveProperty($0, context: $1) }
        XCTAssertEqual(buttons.map(\.title), ["1. +1 555 0100", "2. +1 555 0199", "Cancel"])
        XCTAssertEqual(buttons.map(\.style), [nil, nil, .cancel])
        // The second button's action runs with its own item.
        for child in buttons[1].actions { vm.executeAction(child, context: buttons[1].context) }
        XCTAssertEqual(vm.variableStore.getValue(name: "picked") as? String, "+1 555 0199")
    }

    func testABareObjectIsAListOfOne() throws {
        let action = try decode("""
        { "type": "showAlert", "alertTitle": "Call", "alertActions": { "data": "{{phones}}", "title": "{{item}}" } }
        """)
        XCTAssertEqual(action.alertActions?.items.count, 1)
        let vm = try viewModel()
        let buttons = AlertButtons.make(action.alertActions?.items ?? [], context: vm.getVariableContext()) { vm.resolveProperty($0, context: $1) }
        XCTAssertEqual(buttons.map(\.title), ["+1 555 0100", "+1 555 0199"])
        let plain = try decode(#"{ "type": "showAlert", "alertActions": { "title": "OK" } }"#)
        XCTAssertEqual(plain.alertActions?.items.map(\.title), ["OK"])
    }

    func testAnEmptyOrMissingListMakesNoButtons() throws {
        let action = try decode(#"{ "type": "showAlert", "alertActions": [ { "data": "{{nothing}}", "title": "{{item}}" } ] }"#)
        let vm = try viewModel()
        XCTAssertTrue(AlertButtons.make(action.alertActions?.items ?? [], context: vm.getVariableContext()) { vm.resolveProperty($0, context: $1) }.isEmpty)
    }
}
