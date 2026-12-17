//
//  Inputs2Tests.swift
//  App8EngineTests
//
//  Second inputs batch (0.7.27): span fonts, keyboard values, disabled
//  fields, span weights, leading above.
//

import XCTest
@testable import App8Engine

@MainActor
final class Inputs2Tests: XCTestCase {

    private func all(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(all) }

    private func label(_ id: String, in root: UIView) throws -> UILabel {
        let host = try XCTUnwrap(all(root).first { $0.accessibilityIdentifier == id }, id)
        return try XCTUnwrap(all(host).compactMap { $0 as? UILabel }.first, id)
    }

    /// A span with `fontFamily` at offset 0 stays in its range when the text is set again.
    func testASpanFontAtTheStartStaysInItsRange() throws {
        let h = RenderHarness()
        let root = try h.render("""
        { "type": "view", "id": "page", "content": {
          "variables": { "word": { "type": "string", "initialValue": "Hello" } },
          "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "label", "id": "spanned", "content": { "properties": { "text": "{{word}} world", "spans": [ { "from": 0, "to": 5, "fontFamily": "Georgia" } ] },
            "style": { "text": { "fontSize": 17 } }, "layout": { "top": 100, "leading": 20 } } }
        ] } }
        """)
        root.layoutIfNeeded(); h.drain(0.1)
        let page = try XCTUnwrap(h.viewModel("page", as: CViewModel.self))
        try page.variableStore.setValue(name: "word", value: "Howdy")
        h.drain(0.1); root.layoutIfNeeded()
        try page.variableStore.setValue(name: "word", value: "Hello")
        h.drain(0.1); root.layoutIfNeeded()
        let text = try XCTUnwrap(try label("spanned", in: root).attributedText)
        XCTAssertEqual(text.string, "Hello world")
        let head = text.attribute(.font, at: 1, effectiveRange: nil) as? UIFont
        let tail = text.attribute(.font, at: 8, effectiveRange: nil) as? UIFont
        XCTAssertTrue(head?.familyName.contains("Georgia") == true, "span: \(String(describing: head))")
        XCTAssertFalse(tail?.familyName.contains("Georgia") == true, "the rest keeps the style's font: \(String(describing: tail))")
    }

    /// Span `fontWeight` / `fontStyle` change the range's font only.
    func testSpanWeightAndStyle() throws {
        let h = RenderHarness()
        let root = try h.render("""
        { "type": "view", "id": "page", "content": { "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "label", "id": "weighted", "content": { "properties": { "text": "Due today, really", "spans": [ { "from": 4, "to": 9, "fontWeight": "bold" }, { "from": 11, "to": 17, "fontStyle": "italic" } ] },
            "style": { "text": { "fontSize": 17 } }, "layout": { "top": 100, "leading": 20 } } }
        ] } }
        """)
        root.layoutIfNeeded(); h.drain(0.1)
        let text = try XCTUnwrap(try label("weighted", in: root).attributedText)
        func font(_ i: Int) -> UIFont? { text.attribute(.font, at: i, effectiveRange: nil) as? UIFont }
        func weight(_ f: UIFont?) -> CGFloat { ((f?.fontDescriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any])?[.weight] as? CGFloat) ?? 0 }
        XCTAssertGreaterThan(weight(font(5)), weight(font(1)) + 0.2, "bold in its range")
        XCTAssertTrue(font(12)?.fontDescriptor.symbolicTraits.contains(.traitItalic) == true, "italic in its range")
        XCTAssertFalse(font(1)?.fontDescriptor.symbolicTraits.contains(.traitItalic) == true)
        XCTAssertEqual(font(1)?.pointSize, 17)
    }

    /// `leading: "above"` keeps UIKit's own placement: no baseline raise.
    func testLeadingAbove() throws {
        let h = RenderHarness()
        let root = try h.render("""
        { "type": "view", "id": "page", "content": { "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "label", "id": "split", "content": { "properties": { "text": "Line" }, "style": { "text": { "fontSize": 14, "lineHeight": { "type": "fixed", "value": 30 } } }, "layout": { "top": 100, "leading": 20 } } },
          { "type": "label", "id": "above", "content": { "properties": { "text": "Line" }, "style": { "text": { "fontSize": 14, "lineHeight": { "type": "fixed", "value": 30, "leading": "above" } } }, "layout": { "top": 200, "leading": 20 } } }
        ] } }
        """)
        root.layoutIfNeeded(); h.drain(0.1)
        let split = try label("split", in: root).attributedText?.attribute(.baselineOffset, at: 0, effectiveRange: nil) as? CGFloat
        let above = try label("above", in: root).attributedText?.attribute(.baselineOffset, at: 0, effectiveRange: nil) as? CGFloat
        XCTAssertGreaterThan(split ?? 0, 1, "split raises the baseline by half the leading")
        XCTAssertEqual(above ?? 0, 0, accuracy: 0.01)
        XCTAssertEqual(try label("above", in: root).intrinsicContentSize.height, 30, accuracy: 1)
    }

    /// `system.keyboard` reads as hidden without a keyboard; `system.region` stays.
    func testSystemKeyboardDefault() throws {
        let h = RenderHarness()
        let root = try h.render("""
        { "type": "view", "id": "page", "content": { "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "label", "id": "kb", "content": { "properties": { "text": "{{system.keyboard.isVisible ? 'up' : 'down'}} {{system.keyboard.height}}" } , "layout": { "top": 100, "leading": 20 } } }
        ] } }
        """)
        root.layoutIfNeeded(); h.drain(0.1)
        XCTAssertEqual(try label("kb", in: root).text, "down 0")
    }

    /// A text field whose isEnabled is false shows its `disabled` state, and its own again when enabled.
    func testDisabledState() throws {
        let h = RenderHarness()
        let root = try h.render("""
        { "type": "view", "id": "page", "content": {
          "variables": { "locked": { "type": "boolean", "initialValue": true } },
          "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "textField", "id": "field", "content": { "properties": { "placeholder": "Name", "isEnabled": "{{!locked}}" },
            "style": { "text": { "fontSize": 17, "color": "#000000" } },
            "states": { "disabled": { "style": { "text": { "fontSize": 17, "color": "#999999" } } } },
            "actions": { "onFocus": [ { "type": "updateVariable", "variableName": "locked", "value": false } ] },
            "layout": { "top": 100, "leading": 20, "width": 200, "height": 44 } } }
        ] } }
        """)
        root.layoutIfNeeded(); h.drain(0.2)
        let vm = try XCTUnwrap(h.viewModel("page.field", as: CTextFieldViewModel.self))
        XCTAssertEqual(vm.currentStateName, "disabled")
        let page = try XCTUnwrap(h.viewModel("page", as: CViewModel.self))
        try page.variableStore.setValue(name: "locked", value: false)
        h.drain(0.3)
        XCTAssertNotEqual(vm.currentStateName, "disabled")
        XCTAssertNotNil(vm.component.actions?[.onFocus], "onFocus decodes")
    }
}
