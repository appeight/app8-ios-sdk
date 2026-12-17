//
//  TextViewAutoGrowTests.swift
//  App8EngineTests
//
//  0.7.27: a text view with autoGrow is as tall as its text from the start,
//  between minHeight and maxHeight (text-view.md, "Height from the text").
//

import XCTest
@testable import App8Engine

@MainActor
final class TextViewAutoGrowTests: XCTestCase {

    private func page(_ h: RenderHarness, properties: String) throws -> UITextView {
        try h.render("""
        { "type": "view", "id": "page", "content": {
          "variables": { "notes": { "type": "string", "initialValue": "One line" } },
          "layout": { "width": 390, "height": 844 },
          "children": [
            { "type": "textView", "id": "notes", "content": {
              "properties": \(properties),
              "style": { "text": { "fontSize": 17 } },
              "layout": { "top": 100, "leading": 16, "width": 300 } } }
          ] } }
        """)
        h.superview.layoutIfNeeded()
        h.drain(0.1)
        h.superview.layoutIfNeeded()
        return try XCTUnwrap(h.find(UITextView.self))
    }

    func testAReadOnlyTextViewWithoutAHeightIsAsTallAsItsText() throws {
        let h = RenderHarness()
        let view = try page(h, properties: #"{ "bindVariable": "notes", "autoGrow": true, "isEnabled": false }"#)
        XCTAssertGreaterThanOrEqual(view.frame.height, 44)
        XCTAssertLessThan(view.frame.height, 80)
    }

    func testItGrowsWithTheTextUpToMaxHeightAndScrollsPastIt() throws {
        let h = RenderHarness()
        let view = try page(h, properties: #"{ "bindVariable": "notes", "autoGrow": true, "maxHeight": 120 }"#)
        let one = view.frame.height
        let vm = try XCTUnwrap(h.viewModel("page", as: CViewModel.self))
        try vm.variableStore.setValue(name: "notes", value: "1\n2\n3")
        h.drain(0.1)
        h.superview.layoutIfNeeded()
        XCTAssertGreaterThan(view.frame.height, one)
        XCTAssertFalse(view.isScrollEnabled)
        try vm.variableStore.setValue(name: "notes", value: String(repeating: "line\n", count: 20))
        h.drain(0.1)
        h.superview.layoutIfNeeded()
        XCTAssertEqual(view.frame.height, 120, accuracy: 0.5)
        XCTAssertTrue(view.isScrollEnabled)
    }

    /// A text that arrives after the first layout (loaded data) is shown and
    /// sizes the view: through `text` (an expression) or `bindVariable`, with
    /// and without autoGrow, with scrollEnabled false.
    func testATextThatArrivesLaterIsShownAndSizesTheView() throws {
        let cases = [
            #"{ "text": "{{late}}", "scrollEnabled": false, "isEnabled": false }"#,
            #"{ "text": "{{late}}", "autoGrow": true, "isEnabled": false }"#,
            #"{ "bindVariable": "late", "scrollEnabled": false, "isEnabled": false }"#,
            #"{ "bindVariable": "late", "autoGrow": true }"#,
        ]
        for properties in cases {
            let h = RenderHarness()
            try h.render("""
            { "type": "view", "id": "page", "content": {
              "variables": { "late": { "type": "string", "initialValue": "" } },
              "layout": { "width": 390, "height": 844 },
              "children": [
                { "type": "textView", "id": "terms", "content": {
                  "properties": \(properties),
                  "style": { "text": { "fontSize": 15 } },
                  "layout": { "top": 100, "leading": 16, "width": 300 } } }
              ] } }
            """)
            h.superview.layoutIfNeeded()
            let view = try XCTUnwrap(h.find(UITextView.self))
            let before = view.frame.height
            let vm = try XCTUnwrap(h.viewModel("page", as: CViewModel.self))
            let text = "I agree to the terms of the service and to the privacy rules of this app, which apply to every order."
            try vm.variableStore.setValue(name: "late", value: text)
            h.drain(0.2)
            h.superview.layoutIfNeeded()
            XCTAssertEqual(view.text, text, properties)
            XCTAssertGreaterThan(view.frame.height, before + 10, properties)
        }
    }

    /// The same text again (another variable ticks, or an equal value is
    /// written) leaves the view alone: its selection and scroll stay.
    func testAnEqualTextKeepsSelectionAndScroll() throws {
        let h = RenderHarness()
        try h.render("""
        { "type": "view", "id": "page", "content": {
          "variables": { "late": { "type": "string", "initialValue": "" }, "tick": { "type": "number", "initialValue": 0 } },
          "layout": { "width": 390, "height": 844 },
          "children": [
            { "type": "textView", "id": "terms", "content": {
              "properties": { "text": "{{late}}", "isEnabled": false },
              "style": { "text": { "fontSize": 15 } },
              "layout": { "top": 100, "leading": 16, "width": 300, "height": 60 } } }
          ] } }
        """)
        h.superview.layoutIfNeeded()
        let view = try XCTUnwrap(h.find(UITextView.self))
        let vm = try XCTUnwrap(h.viewModel("page", as: CViewModel.self))
        let text = String(repeating: "A line of the terms.\n", count: 12)
        try vm.variableStore.setValue(name: "late", value: text)
        h.drain(0.2)
        view.selectedRange = NSRange(location: 5, length: 4)
        view.contentOffset.y = 40
        for i in 1...5 { try vm.variableStore.setValue(name: "tick", value: i) }
        try vm.variableStore.setValue(name: "late", value: text)
        h.drain(0.2)
        XCTAssertEqual(view.selectedRange, NSRange(location: 5, length: 4))
        XCTAssertEqual(view.contentOffset.y, 40, accuracy: 0.5)
    }
}
