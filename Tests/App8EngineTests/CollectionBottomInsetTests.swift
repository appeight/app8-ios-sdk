//
//  CollectionBottomInsetTests.swift
//  App8EngineTests
//
//  collections.md, "The bottom inset": a vertical list's contentInsets.bottom
//  lies below its last row twice (the section's padding and the scroll room);
//  a full-frame list (itemHeight "fill" or vertical paging) has it once.
//

import XCTest
@testable import App8Engine

@MainActor
final class CollectionBottomInsetTests: XCTestCase {

    private func roomBelowLastRow(_ layout: String) throws -> CGFloat {
        let h = RenderHarness()
        _ = try h.render("""
        { "id": "root", "type": "view", "content": {
            "variables": { "rows": { "type": "array", "initialValue": [ { "id": "a" }, { "id": "b" }, { "id": "c" } ] } },
            "layout": { "width": 390, "height": 844 },
            "children": [ { "id": "list", "type": "collection", "content": {
              "properties": { "data": "{{rows}}", "layout": \(layout) },
              "layout": { "leading": 0, "trailing": 0, "top": 0, "bottom": 0 },
              "templates": { "row": { "type": "view", "id": "row", "content": { "layout": { "height": 44 } } } },
              "templateName": "row"
            } } ] } }
        """)
        h.drain(0.3)
        let view = try XCTUnwrap(h.find(CCollectionView.self))
        let cv = try XCTUnwrap(h.find(UICollectionView.self, in: view))
        cv.layoutIfNeeded()
        let n = cv.numberOfItems(inSection: 0)
        XCTAssertEqual(n, 3)
        let last = try XCTUnwrap(cv.collectionViewLayout.layoutAttributesForItem(at: IndexPath(item: n - 1, section: 0))).frame.maxY
        return cv.contentSize.height + cv.contentInset.bottom - last
    }

    func testAVerticalListHasItsBottomInsetTwice() throws {
        XCTAssertEqual(try roomBelowLastRow(#"{ "type": "vertical", "contentInsets": { "bottom": 20 } }"#), 40, accuracy: 0.5)
        XCTAssertEqual(try roomBelowLastRow(#"{ "type": "vertical", "itemHeight": 44, "contentInsets": { "bottom": 20 } }"#), 40, accuracy: 0.5)
        XCTAssertEqual(try roomBelowLastRow(#"{ "type": "grid", "columns": 2, "contentInsets": { "bottom": 20 } }"#), 40, accuracy: 0.5)
    }

    func testAFullFrameListHasItOnce() throws {
        XCTAssertEqual(try roomBelowLastRow(#"{ "type": "vertical", "itemHeight": "fill", "contentInsets": { "bottom": 20 } }"#), 20, accuracy: 0.5)
    }
}
