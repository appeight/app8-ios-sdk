import XCTest
@testable import App8Engine

/// An alert button's `action` is a single action or a list, like every other
/// trigger, e.g. clear a list and then send a DELETE.
final class AlertActionListTests: XCTestCase {
    func testAlertButtonActionList() throws {
        let json = #"{ "type": "showAlert", "alertTitle": "Delete all?", "alertActions": [ { "title": "Cancel", "style": "cancel" }, { "title": "Delete", "style": "destructive", "action": [ { "type": "updateVariable", "variableName": "items", "value": [] }, { "type": "request", "method": "DELETE", "url": "https://example.com/items" } ] } ] }"#
        let action = try JSONDecoder().decode(DSL.Model.Action.self, from: Data(json.utf8))
        let buttons = try XCTUnwrap(action.alertActions?.items)
        XCTAssertEqual(buttons.count, 2)
        XCTAssertEqual(buttons[1].actions.map(\.type), [.updateVariable, .request])
        XCTAssertTrue(buttons[0].actions.isEmpty)
    }

    func testAlertButtonSingleAction() throws {
        let json = #"{ "type": "showAlert", "alertActions": [ { "title": "OK", "action": { "type": "dismiss" } } ] }"#
        let action = try JSONDecoder().decode(DSL.Model.Action.self, from: Data(json.utf8))
        XCTAssertEqual(action.alertActions?.items.first?.actions.count, 1)
    }
}
