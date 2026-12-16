//
//  TextFieldInsetsTests.swift
//  App8EngineTests
//
//  0.7.27 text field `spellCheck` and `textInsets` (text-field.md).
//

import XCTest
@testable import App8Engine

@MainActor
final class TextFieldInsetsTests: XCTestCase {

    private func all(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(all) }

    private func page(_ h: RenderHarness, props: String) throws -> (UIView, UITextField) {
        let root = try h.render("""
        { "type": "view", "id": "page", "content": {
          "variables": { "tagText": { "type": "string", "initialValue": "" } },
          "layout": { "width": 390, "height": 844 },
          "children": [
            { "type": "textField", "id": "tagField", "content": {
              "properties": { "bindVariable": "tagText" \(props) },
              "style": { "padding": { "left": 20, "right": 20 } },
              "layout": { "top": 100, "leading": 16, "width": 300, "height": 44 } } }
          ] } }
        """)
        root.layoutIfNeeded()
        return (root, try XCTUnwrap(all(root).compactMap { $0 as? UITextField }.first))
    }

    func testSpellCheckFalseSwitchesOffSpellingCorrectionAndPrediction() throws {
        let h = RenderHarness()
        let (_, field) = try page(h, props: #", "spellCheck": false"#)
        XCTAssertEqual(field.spellCheckingType, .no)
        XCTAssertEqual(field.autocorrectionType, .no)
        XCTAssertEqual(field.inlinePredictionType, .no)
    }

    func testSpellCheckDefaultLeavesTheSystemDefaults() throws {
        let h = RenderHarness()
        let (_, field) = try page(h, props: "")
        XCTAssertEqual(field.spellCheckingType, .default)
        XCTAssertEqual(field.autocorrectionType, .default)
    }

    func testTextInsetsWinOverPaddingAndFollowTheirExpression() throws {
        let h = RenderHarness()
        let (root, field) = try page(h, props: #", "textInsets": { "trailing": "{{tagText == '' ? 12 : 44}}" }"#)
        XCTAssertEqual(field.frame.minX, 20, accuracy: 0.5, "leading from style.padding")
        XCTAssertEqual(field.frame.maxX, 300 - 12, accuracy: 0.5, "trailing from textInsets")
        let vm = try XCTUnwrap(h.viewModel("page", as: CViewModel.self))
        try vm.variableStore.setValue(name: "tagText", value: "work")
        h.drain(0.3)
        root.layoutIfNeeded()
        XCTAssertEqual(field.frame.maxX, 300 - 44, accuracy: 0.5, "the text ends before the button")
    }

    func testTextInsetsWithoutPaddingKeepTheDefaultEdges() throws {
        let h = RenderHarness()
        let root = try h.render("""
        { "type": "view", "id": "page", "content": { "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "textField", "id": "f", "content": { "properties": { "textInsets": { "leading": 40 } },
            "layout": { "top": 0, "leading": 0, "width": 300, "height": 44 } } } ] } }
        """)
        root.layoutIfNeeded()
        let field = try XCTUnwrap(all(root).compactMap { $0 as? UITextField }.first)
        XCTAssertEqual(field.frame.minX, 40, accuracy: 0.5)
        XCTAssertEqual(field.frame.maxX, 300 - 12, accuracy: 0.5)
    }
}
