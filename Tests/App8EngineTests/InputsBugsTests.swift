//
//  InputsBugsTests.swift
//  App8EngineTests
//
//  0.7.27 inputs: fixes to text fields, focus, onEvent lists, short
//  materials, undefined names in labels and dismissKeyboardOnTap.
//

import XCTest
@testable import App8Engine

@MainActor
final class InputsBugsTests: XCTestCase {

    private func all(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(all) }

    private func action(_ json: String) throws -> DSL.Model.Action {
        try JSONDecoder().decode(DSL.Model.Action.self, from: Data(json.utf8))
    }

    /// A page with two fields in a card and a button outside it.
    private func form(_ h: RenderHarness, fieldProps: String = "", fieldActions: String = "{}") throws -> UIView {
        try h.render("""
        { "type": "view", "id": "page", "content": {
          "variables": {
            "title": { "type": "string", "initialValue": "" },
            "note": { "type": "string", "initialValue": "" },
            "seen": { "type": "string", "initialValue": "" },
            "log": { "type": "array", "initialValue": [] },
            "locked": { "type": "boolean", "initialValue": false }
          },
          "layout": { "width": 390, "height": 844 },
          "children": [
            { "type": "view", "id": "card", "content": { "layout": { "top": 100, "leading": 0, "width": 390, "height": 120 }, "children": [
              { "type": "textField", "id": "titleField", "content": {
                "properties": { "bindVariable": "title" \(fieldProps) },
                "layout": { "top": 0, "leading": 16, "width": 300, "height": 44 },
                "actions": \(fieldActions) } },
              { "type": "textField", "id": "noteField", "content": {
                "properties": { "bindVariable": "note" },
                "layout": { "top": 60, "leading": 16, "width": 300, "height": 44 } } }
            ] } },
            { "type": "button", "id": "save", "content": { "properties": { "text": "Save" },
              "layout": { "top": 300, "leading": 16, "width": 200, "height": 44 } } }
          ] } }
        """)
    }

    private func type(_ h: RenderHarness, _ field: UITextField, _ text: String) {
        field.text = text
        h.fire(field, .editingChanged)
    }

    // MARK: - onEvent takes an action list

    func testOnEventActionListDecodesAndRunsInOrder() throws {
        let h = RenderHarness()
        try h.render("""
        { "type": "view", "id": "page", "content": {
          "variables": { "log": { "type": "array", "initialValue": [] } },
          "layout": { "width": 390, "height": 844 },
          "onEvent": [ { "event": "appear", "action": [
            { "type": "appendToArray", "variableName": "log", "value": "one" },
            { "type": "appendToArray", "variableName": "log", "value": "two" } ] } ] } }
        """)
        let vm = try XCTUnwrap(h.viewModel("page", as: CViewModel.self))
        XCTAssertEqual(vm.variableStore.getValue(name: "log") as? [String], ["one", "two"])
        let single = try JSONDecoder().decode(DSL.Model.EventTrigger.self, from: Data(#"{ "event": "timer", "delay": 1, "action": { "type": "dismissKeyboard" } }"#.utf8))
        XCTAssertEqual(single.actions.count, 1)
    }

    // MARK: - focus takes an id unique on the screen

    func testFocusFindsAFieldByIdFromAButtonOutsideItsContainer() throws {
        let h = RenderHarness()
        try form(h)
        let button = try XCTUnwrap(h.viewModel("page.save", as: CButtonViewModel.self))
        button.executeAction(try action(#"{ "type": "focus", "target": "noteField" }"#))
        XCTAssertEqual(h.service.context.focusManager.currentFocusId, "page.card.noteField")
        button.executeAction(try action(#"{ "type": "focus", "target": "card.titleField" }"#))
        XCTAssertEqual(h.service.context.focusManager.currentFocusId, "page.card.titleField", "a relative path")
        button.executeAction(try action(#"{ "type": "focus", "target": "page.card.noteField" }"#))
        XCTAssertEqual(h.service.context.focusManager.currentFocusId, "page.card.noteField", "a full path")
    }

    func testFocusTargetThatIsNotUniqueDoesNothing() {
        let fm = FocusManager()
        let a = UIView(), b = UIView()
        fm.register(id: "page.left.name", view: a)
        fm.register(id: "page.right.name", view: b)
        XCTAssertNil(fm.resolve(target: "name", from: "page.save"))
        XCTAssertEqual(fm.resolve(target: "left.name", from: "page.save"), "page.left.name")
        XCTAssertNil(fm.resolve(target: "name", from: "other.save"), "another screen's field")
    }

    // MARK: - maxLength advances only with advanceWhenFull

    func testMaxLengthAloneKeepsTheFocus() throws {
        let h = RenderHarness()
        let root = try form(h, fieldProps: #", "maxLength": 3"#)
        let field = try XCTUnwrap(all(root).compactMap { $0 as? UITextField }.first)
        h.service.context.focusManager.didFocus(id: "page.card.titleField")
        type(h, field, "abc")
        XCTAssertEqual(h.service.context.focusManager.currentFocusId, "page.card.titleField")
    }

    func testAdvanceWhenFullMovesTheFocusOn() throws {
        let h = RenderHarness()
        let root = try form(h, fieldProps: #", "maxLength": 1, "advanceWhenFull": true"#)
        let field = try XCTUnwrap(all(root).compactMap { $0 as? UITextField }.first)
        h.service.context.focusManager.didFocus(id: "page.card.titleField")
        type(h, field, "7")
        XCTAssertEqual(h.service.context.focusManager.currentFocusId, "page.card.noteField")
    }

    // MARK: - Return: onSubmit, then tap; the text is written first

    func testReturnRunsOnSubmitThenTapWithTheTextWritten() throws {
        let h = RenderHarness()
        let root = try form(h, fieldActions: """
        { "onSubmit": [ { "type": "appendToArray", "variableName": "log", "value": "submit {{title}}" } ],
          "tap": [ { "type": "appendToArray", "variableName": "log", "value": "tap" } ] }
        """)
        let field = try XCTUnwrap(all(root).compactMap { $0 as? UITextField }.first)
        type(h, field, "Plan")
        _ = field.delegate?.textFieldShouldReturn?(field)
        let vm = try XCTUnwrap(h.viewModel("page", as: CViewModel.self))
        XCTAssertEqual(vm.variableStore.getValue(name: "log") as? [String], ["submit Plan", "tap"])
    }

    func testAnActionReadsTheTextTypedJustBefore() throws {
        let h = RenderHarness()
        let root = try form(h)
        let field = try XCTUnwrap(all(root).compactMap { $0 as? UITextField }.first)
        type(h, field, "Call back")
        // No run loop turn: the 50 ms write has not happened yet.
        let button = try XCTUnwrap(h.viewModel("page.save", as: CButtonViewModel.self))
        button.executeAction(try action(#"{ "type": "updateVariable", "variableName": "seen", "value": "{{title}}" }"#))
        XCTAssertEqual(button.variableStore.getValue(name: "seen") as? String, "Call back")
    }

    func testTheTextIsStillWrittenAfterTheDelay() throws {
        let h = RenderHarness()
        let root = try form(h)
        let field = try XCTUnwrap(all(root).compactMap { $0 as? UITextField }.first)
        type(h, field, "Later")
        let vm = try XCTUnwrap(h.viewModel("page", as: CViewModel.self))
        // Waits for the write instead of a fixed time: a busy Mac runs the delayed write later.
        let deadline = Date().addingTimeInterval(3)
        while vm.variableStore.getValue(name: "title") as? String != "Later", Date() < deadline { h.drain(0.02) }
        XCTAssertEqual(vm.variableStore.getValue(name: "title") as? String, "Later")
    }

    // MARK: - characters

    func testCharactersKeepsOnlyTheClass() {
        XCTAssertEqual(TextInputValidation.keepCharacters("a1-b2", characters: "0-9"), "12")
        XCTAssertEqual(TextInputValidation.keepCharacters("ab C", characters: "[A-Za-z ]"), "ab C")
        XCTAssertEqual(TextInputValidation.keepCharacters("x", characters: "z-a"), "x", "an invalid class keeps the text")
    }

    func testCharactersFiltersAPastedText() throws {
        let h = RenderHarness()
        let root = try form(h, fieldProps: #", "characters": "0-9", "maxLength": 4"#)
        let field = try XCTUnwrap(all(root).compactMap { $0 as? UITextField }.first)
        let ok = field.delegate?.textField?(field, shouldChangeCharactersIn: NSRange(location: 0, length: 0), replacementString: "1a2b3")
        XCTAssertEqual(ok, false)
        XCTAssertEqual(field.text, "123")
    }

    func testInputMaskFormatsDigits() {
        XCTAssertEqual(TextInputValidation.formatWithMask(text: "1234567", mask: "### ####"), "123 4567")
        XCTAssertEqual(TextInputValidation.formatWithMask(text: "12ab", mask: "##-##"), "12")
    }

    // MARK: - isEnabled false refuses changes

    func testDisabledFieldRefusesChangesAndFollowsAnExpression() throws {
        let h = RenderHarness()
        let root = try form(h, fieldProps: #", "isEnabled": "{{!locked}}""#)
        let field = try XCTUnwrap(all(root).compactMap { $0 as? UITextField }.first)
        XCTAssertTrue(field.isEnabled)
        let vm = try XCTUnwrap(h.viewModel("page", as: CViewModel.self))
        try vm.variableStore.setValue(name: "locked", value: true)
        h.drain(0.3)
        let refused = field.delegate?.textField?(field, shouldChangeCharactersIn: NSRange(location: 0, length: 0), replacementString: "x")
        XCTAssertEqual(refused, false)
        if !field.isFirstResponder { XCTAssertFalse(field.isEnabled) }
    }

    func testDisabledFocusedFieldKeepsTheFocus() throws {
        let h = RenderHarness()
        let root = try form(h, fieldProps: #", "isEnabled": "{{!locked}}""#)
        let field = try XCTUnwrap(all(root).compactMap { $0 as? UITextField }.first)
        guard field.becomeFirstResponder() else { throw XCTSkip("no first responder in this test host") }
        let vm = try XCTUnwrap(h.viewModel("page", as: CViewModel.self))
        try vm.variableStore.setValue(name: "locked", value: true)
        h.drain(0.3)
        XCTAssertTrue(field.isFirstResponder)
        field.resignFirstResponder()
        XCTAssertFalse(field.isEnabled, "disabled once it lost the focus")
    }

    // MARK: - Short material form

    func testShortMaterialFormDecodes() throws {
        let material = try JSONDecoder().decode(DSL.Model.Style.Material.self, from: Data("""
        [ { "fill": { "solid": "#F5F5F5" } }, { "corner": { "radius": 8 } }, { "outline": { "lineWidth": 2, "fill": { "solid": "#007AFF" } } } ]
        """.utf8))
        XCTAssertEqual(material.layers.map { "\($0.type)" }.count, 3)
        XCTAssertTrue(material.layers[0].type.isKeyed(.fill))
        XCTAssertTrue(material.layers[1].type.isKeyed(.corner))
        XCTAssertTrue(material.layers[2].type.isKeyed(.outline))
        XCTAssertNotNil(material.layers[0].asEntity())
    }

    func testShortMaterialDrawsOnAView() throws {
        let h = RenderHarness()
        let root = try h.render("""
        { "type": "view", "id": "page", "content": { "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "view", "id": "box", "content": { "layout": { "top": 0, "leading": 0, "width": 100, "height": 50 },
            "style": { "material": [ { "fill": { "solid": "#FF0000" } }, { "corner": { "radius": 8 } } ] } } } ] } }
        """)
        root.layoutIfNeeded()
        let material = try XCTUnwrap(all(root).compactMap { $0 as? MaterialView }.first)
        XCTAssertFalse(material.isHidden)
        XCTAssertGreaterThan(all(material).count + (material.layer.sublayers?.count ?? 0), 1, "the material has layers")
    }

    // MARK: - A name not given shows nothing

    func testLabelWithAParameterNotGivenIsEmpty() throws {
        let h = RenderHarness()
        let root = try h.render("""
        { "type": "view", "id": "page", "content": { "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "label", "id": "a", "content": { "properties": { "text": "{{taskName}}" }, "layout": { "top": 0, "leading": 0 } } },
          { "type": "label", "id": "b", "content": { "properties": { "text": "Due {{dueDate}}" }, "layout": { "top": 40, "leading": 0 } } },
          { "type": "label", "id": "c", "content": { "properties": { "text": "{{1 +}}" }, "layout": { "top": 80, "leading": 0 } } } ] } }
        """)
        let labels = all(root).compactMap { $0 as? UILabel }.map { $0.text ?? "" }
        XCTAssertTrue(labels.contains(""), "\(labels)")
        XCTAssertTrue(labels.contains("Due "), "\(labels)")
        XCTAssertFalse(labels.contains { $0.contains("taskName") || $0.contains("dueDate") })
    }

    // MARK: - dismissKeyboardOnTap: false

    func testDismissKeyboardOnTapFalseKeepsTheKeyboard() async throws {
        let service = RenderHarness().service
        let off = try JSONDecoder().decode(DSL.Model.Component.`Any`.self, from: Data("""
        { "type": "screen", "id": "s", "content": { "dismissKeyboardOnTap": false, "children": [] } }
        """.utf8))
        let on = try JSONDecoder().decode(DSL.Model.Component.`Any`.self, from: Data("""
        { "type": "screen", "id": "t", "content": { "children": [] } }
        """.utf8))
        let a = await service.renderScreen(off, screenId: "s")
        let b = await service.renderScreen(on, screenId: "t")
        XCTAssertEqual((a as? BaseViewController)?.endsEditingOnTap, false)
        XCTAssertEqual((b as? BaseViewController)?.endsEditingOnTap, true)
    }
}
