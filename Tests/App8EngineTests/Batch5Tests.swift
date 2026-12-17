//
//  Batch5Tests.swift
//  App8EngineTests
//
//  0.7.27, fifth batch: lists inside list cells (scrollToItem and
//  currentPageVariable; an empty list that does not scroll).
//

import XCTest
@testable import App8Engine

@MainActor
final class Batch5Tests: XCTestCase {

    private func all(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(all) }

    private func render(_ json: String, store: VariableStore, harness: RenderHarness) throws {
        let component = try JSONDecoder().decode(DSL.Model.Component.Any.self, from: Data(json.utf8))
        harness.service.renderComponent(component, superview: harness.superview, parentPath: nil, parentVariableStore: store)
        harness.superview.layoutIfNeeded()
    }

    private func collection(_ id: String, in harness: RenderHarness) -> UICollectionView? {
        all(harness.superview).first { $0.accessibilityIdentifier == id }.flatMap { host in
            all(host).compactMap { $0 as? UICollectionView }.first
        }
    }

    /// A screen-level list of one row (or a header) holding: a horizontal
    /// pager (390 wide pages), a vertical wheel of 20 pt rows paged by row,
    /// and a horizontal rail placed by `scrollToItem`.
    private static func nested(inHeader: Bool) -> String {
        let inner = #"""
        { "id": "holder", "type": "view", "content": { "layout": { "height": 420 }, "children": [
          { "type": "collection", "id": "pager", "content": {
            "layout": { "top": 0, "leading": 0, "trailing": 0, "height": 200 },
            "properties": { "data": "{{pages}}", "layout": { "type": "horizontal", "itemWidth": "fill", "itemHeight": "fill", "pagingStyle": "paging", "currentPageVariable": "page" } },
            "template": { "id": "p", "type": "view", "content": { "children": [
              { "type": "label", "id": "pl", "content": { "properties": { "text": "{{item.id}}" }, "layout": { "top": 0, "leading": 0 } } } ] } } } },
          { "type": "collection", "id": "wheel", "content": {
            "layout": { "top": 210, "leading": 0, "width": 100, "height": 100 },
            "properties": { "data": "{{rows}}", "layout": { "type": "vertical", "itemHeight": 20, "pagingStyle": "paging", "currentPageVariable": "row",
              "contentInsets": { "top": 40, "bottom": 40 } } },
            "template": { "id": "r", "type": "view", "content": { "children": [
              { "type": "label", "id": "rl", "content": { "properties": { "text": "{{item.id}}" }, "layout": { "top": 0, "leading": 0 } } } ] } } } },
          { "type": "collection", "id": "rail", "content": {
            "layout": { "top": 320, "leading": 0, "trailing": 0, "height": 36 },
            "properties": { "data": "{{chips}}", "scrollToItem": { "id": "{{chip}}" },
              "layout": { "type": "horizontal", "itemWidth": 80, "itemHeight": 36, "itemSpacing": 8, "contentInsets": { "left": 16, "right": 16 } } },
            "template": { "id": "c", "type": "view", "content": { "children": [
              { "type": "label", "id": "cl", "content": { "properties": { "text": "{{item.id}}" }, "layout": { "top": 0, "leading": 0 } } } ] } } } }
        ] } }
        """#
        let outerTemplate = inHeader
            ? #"{ "id": "row", "type": "view", "content": { "layout": { "height": 44 } } }"#
            : inner
        let header = inHeader ? #", "defaultSectionHeader": \#(inner)"# : ""
        let grouping = inHeader ? #", "groupBy": "item.g""# : ""
        return """
        { "type": "view", "id": "root", "content": { "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "collection", "id": "outer", "content": {
            "layout": { "top": 0, "leading": 0, "width": 390, "height": 844 },
            "properties": { "data": "{{outer}}", "layout": { "type": "vertical" }\(grouping) },
            "template": \(outerTemplate)\(header) } }
        ] } }
        """
    }

    private func store() throws -> VariableStore {
        let store = VariableStore()
        func define(_ name: String, _ type: VariableType, _ value: Any) throws {
            try store.defineVariable(name: name, definition: VariableDefinition(type: type, initialValue: value))
        }
        try define("outer", .array, [["id": "o0", "g": "s"]])
        try define("pages", .array, (0..<5).map { ["id": "p\($0)"] })
        try define("rows", .array, (0..<20).map { ["id": "r\($0)"] })
        try define("chips", .array, (0..<12).map { ["id": "c\($0)"] })
        try define("page", .number, 2)
        try define("row", .number, 3)
        try define("chip", .string, "c8")
        return store
    }

    private func check(inHeader: Bool) throws {
        let harness = RenderHarness()
        let store = try store()
        try render(Self.nested(inHeader: inHeader), store: store, harness: harness)
        harness.drain(0.6)
        harness.superview.layoutIfNeeded()
        let pager = try XCTUnwrap(collection("pager", in: harness), "pager")
        let wheel = try XCTUnwrap(collection("wheel", in: harness), "wheel")
        let rail = try XCTUnwrap(collection("rail", in: harness), "rail")
        let pagerX = { pager.contentOffset.x + (pager.subviews.compactMap { $0 as? UIScrollView }.first?.contentOffset.x ?? 0) }
        XCTAssertEqual(pagerX(), 2 * 390, accuracy: 1, "pager opens on page 2")
        XCTAssertEqual(wheel.contentOffset.y + wheel.adjustedContentInset.top, 3 * 20, accuracy: 1, "wheel opens on row 3")
        let railX = rail.contentOffset.x + (rail.subviews.compactMap { $0 as? UIScrollView }.filter { $0 !== rail }.first?.contentOffset.x ?? 0)
        XCTAssertGreaterThan(railX, 300, "rail scrolled to chip 8")

        try store.setValue(name: "page", value: 4)
        try store.setValue(name: "row", value: 7)
        harness.drain(0.8)
        XCTAssertEqual(pagerX(), 4 * 390, accuracy: 1, "a later write pages the nested pager")
        XCTAssertEqual(wheel.contentOffset.y + wheel.adjustedContentInset.top, 7 * 20, accuracy: 1, "and the nested wheel")
    }

    func testNestedListInACellFollowsItsPageAndScrollToItem() throws {
        try check(inHeader: false)
    }

    func testNestedListInAHeaderFollowsItsPageAndScrollToItem() throws {
        try check(inHeader: true)
    }

    /// A nested list that does not scroll, sized by its content, whose data
    /// becomes empty: its height goes to 0 (its content insets).
    func testNestedNonScrollingListShrinksWhenItsDataEmpties() throws {
        let harness = RenderHarness()
        let store = VariableStore()
        try store.defineVariable(name: "outer", definition: VariableDefinition(type: .array, initialValue: [["id": "o0"]]))
        try store.defineVariable(name: "tags", definition: VariableDefinition(type: .array, initialValue: (0..<4).map { ["id": "t\($0)"] }))
        try render("""
        { "type": "view", "id": "root", "content": { "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "collection", "id": "outer", "content": {
            "layout": { "top": 0, "leading": 0, "width": 390, "height": 844 },
            "properties": { "data": "{{outer}}", "layout": { "type": "vertical" } },
            "template": { "id": "row", "type": "view", "content": { "children": [
              { "type": "collection", "id": "tags", "content": {
                "layout": { "top": 0, "leading": 0, "trailing": 0, "bottom": 0 },
                "properties": { "data": "{{tags}}", "layout": { "type": "vertical", "itemHeight": 30, "scrollEnabled": false } },
                "template": { "id": "t", "type": "view", "content": { "children": [
                  { "type": "label", "id": "tl", "content": { "properties": { "text": "{{item.id}}" }, "layout": { "top": 0, "leading": 0 } } } ] } } } }
            ] } } } }
        ] } }
        """, store: store, harness: harness)
        harness.drain(0.5)
        harness.superview.layoutIfNeeded()
        let inner = try XCTUnwrap(collection("tags", in: harness))
        XCTAssertEqual(inner.frame.height, 120, accuracy: 1, "four rows of 30")
        try store.setValue(name: "tags", value: [Any]())
        harness.drain(0.6)
        harness.superview.layoutIfNeeded()
        XCTAssertEqual(inner.frame.height, 0, accuracy: 1, "empty: no height left")
        try store.setValue(name: "tags", value: [["id": "x"]])
        harness.drain(0.6)
        harness.superview.layoutIfNeeded()
        XCTAssertEqual(inner.frame.height, 30, accuracy: 1, "and it grows again")
    }
}
