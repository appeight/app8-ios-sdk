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
}
