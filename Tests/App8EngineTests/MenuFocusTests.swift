//
//  MenuFocusTests.swift
//  App8EngineTests
//
//  text-field.md, "Focus": a system menu (a picker's menu, a context menu)
//  leaves the focus and the keyboard where they are.
//

import XCTest
import UIKit
@testable import App8Engine

@MainActor
final class MenuFocusTests: XCTestCase {

    static let json = """
    { "type": "view", "id": "page", "content": {
        "variables": { "day": { "type": "string", "initialValue": "mon" }, "note": { "type": "string", "initialValue": "" } },
        "layout": { "constraints": [ { "type": "edges", "target": "superview" } ] },
        "children": [
          { "type": "textField", "id": "field", "content": {
              "properties": { "bindVariable": "note", "placeholder": "Note" },
              "layout": { "top": 40, "leading": 16, "trailing": -16, "height": 44 } } },
          { "type": "picker", "id": "day", "content": {
              "properties": { "bindVariable": "day", "displayMode": "menu",
                "options": [ { "value": "mon", "label": "Monday" }, { "value": "tue", "label": "Tuesday" } ] },
              "layout": { "top": 100, "leading": 16, "height": 44 } } }
        ] } }
    """

    override func tearDown() {
        // No token outlives a test.
        for token in 0...200 { MenuPresence.ended(token) }
        super.tearDown()
    }

    func testThePickersMenuButtonTellsWhenItsMenuIsUp() throws {
        let h = RenderHarness()
        try h.render(Self.json)
        h.drain(0.2)
        let button = try XCTUnwrap(h.find(MenuButton.self), "the picker's menu button keeps the focus while its menu is up")
        XCTAssertTrue(button.showsMenuAsPrimaryAction)
        XCTAssertNotNil(button.menu)
    }

    func testAFieldKeepsTheFocusWhileAMenuIsUp() throws {
        let h = RenderHarness()
        try h.render(Self.json)
        h.drain(0.2)
        let field = try XCTUnwrap(h.find(UITextField.self))
        let delegate = try XCTUnwrap(field.delegate)
        XCTAssertEqual(delegate.textFieldShouldEndEditing?(field), true)

        let token = MenuPresence.opening()
        MenuPresence.shown(token)
        XCTAssertTrue(MenuPresence.isOpen)
        XCTAssertEqual(delegate.textFieldShouldEndEditing?(field), false, "the menu does not take the focus")
        MenuPresence.ended(token)
        XCTAssertFalse(MenuPresence.isOpen)
        XCTAssertEqual(delegate.textFieldShouldEndEditing?(field), true)
    }

    func testAMenuThatNeverShowsLetsGo() {
        _ = MenuPresence.opening()
        XCTAssertTrue(MenuPresence.isOpen)
        let gone = expectation(description: "released")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            XCTAssertFalse(MenuPresence.isOpen)
            gone.fulfill()
        }
        wait(for: [gone], timeout: 3)
    }
}
