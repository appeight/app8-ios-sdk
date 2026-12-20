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

    /// `parseJSON(text)`: the value, nil when the text is no JSON; plain data (variables.md).
    func testParseJSON() throws {
        let store = VariableStore()
        let eval = { (e: String) in try ExpressionEvaluator().evaluate(ExpressionParser().parse(e), context: VariableContext(store: store)) }
        XCTAssertEqual(try eval(#"{{parseJSON('{"a":[1,2],"b":"x"}').a[1]}}"#) as? Int, 2)
        XCTAssertEqual(try eval(#"{{parseJSON('{"a":[1,2],"b":"x"}').b}}"#) as? String, "x")
        XCTAssertEqual(try eval("{{parseJSON('[true, null]')[0]}}") as? Bool, true)
        XCTAssertEqual(try eval("{{parseJSON('7')}}") as? Int, 7)
        XCTAssertNil(try eval("{{parseJSON('not json')}}"))
        XCTAssertNil(try eval("{{parseJSON(5)}}"))
        XCTAssertEqual(try eval(#"{{parseJSON('"{{secret}}"')}}"#) as? String, "{{secret}}")
    }

    /// `shadow` in a text style and on an icon follows the glyphs: a shadow on
    /// the drawing view's own layer, no path, unclipped (styles.md, Text shadow).
    func testTextAndSymbolShadow() throws {
        let harness = RenderHarness()
        try render("""
        { "type": "view", "id": "root", "content": { "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "label", "id": "t", "content": { "properties": { "text": "Shadowed" },
            "style": { "text": { "fontSize": 20, "color": "#FFFFFF", "shadow": { "color": "#000000", "radius": 4, "offset": { "y": 2 }, "opacity": 0.5 } } },
            "layout": { "top": 100, "leading": 20 } } },
          { "type": "label", "id": "plain", "content": { "properties": { "text": "Plain" }, "style": { "text": { "fontSize": 20, "shadow": "soft" } },
            "layout": { "top": 140, "leading": 20 } } },
          { "type": "icon", "id": "i", "content": { "properties": { "type": "symbol", "name": "star.fill",
            "shadow": [{ "color": "#000000", "radius": 3 }, { "color": "#FF0000", "radius": 9 }] },
            "layout": { "top": 200, "leading": 20, "width": 24, "height": 24 } } }
        ] } }
        """, store: VariableStore(), harness: harness)
        harness.drain(0.3)
        let labels = all(harness.superview).compactMap { $0 as? UILabel }
        let shadowed = try XCTUnwrap(labels.first { $0.text == "Shadowed" || $0.attributedText?.string == "Shadowed" })
        XCTAssertEqual(shadowed.layer.shadowOpacity, 0.5, accuracy: 0.001)
        XCTAssertEqual(shadowed.layer.shadowRadius, 4)
        XCTAssertEqual(shadowed.layer.shadowOffset, CGSize(width: 0, height: 2))
        XCTAssertNil(shadowed.layer.shadowPath, "from the glyphs, not a box")
        let plain = try XCTUnwrap(labels.first { $0.text == "Plain" || $0.attributedText?.string == "Plain" })
        XCTAssertEqual(plain.layer.shadowOpacity, 0, "a shadow that is no layer draws nothing")
        let images = all(harness.superview).compactMap { $0 as? UIImageView }.filter { $0.image != nil }
        let star = try XCTUnwrap(images.first { $0.layer.shadowOpacity > 0 }, "the symbol casts a shadow")
        XCTAssertEqual(star.layer.shadowRadius, 3, "the first layer counts")
        XCTAssertFalse(star.clipsToBounds, "unclipped, or the shadow would be cut")
    }

    /// Context menu dividers become inline sections (no line at an end or two
    /// in a row), and a preview without a component is the platter around the
    /// component itself: bounds grown by `insets`, the material's fill colour.
    func testContextMenuDividersAndPlatter() throws {
        let harness = RenderHarness()
        try harness.render("""
        { "type": "view", "id": "card", "content": {
          "layout": { "width": 160, "height": 100 },
          "contextMenu": {
            "preview": { "insets": 12, "corner": 24, "material": [ { "id": "p", "type": "fill", "content": { "solid": "#FF0000" } } ] },
            "items": [
              { "type": "divider" },
              { "id": "a", "title": "A", "actions": [] },
              { "id": "b", "title": "B", "actions": [] },
              { "type": "divider" }, { "type": "divider" },
              { "id": "c", "title": "C", "destructive": true, "actions": [] },
              { "type": "divider" },
              { "id": "d", "title": "D", "hidden": true, "actions": [] }
            ]
          }
        } }
        """)
        harness.superview.layoutIfNeeded()
        let view = try XCTUnwrap(harness.find(CView.self))
        let interaction = try XCTUnwrap(view.interactions.compactMap { $0 as? UIContextMenuInteraction }.first)
        let binder = try XCTUnwrap(interaction.delegate as? ContextMenuBinder)
        let menu = try XCTUnwrap(binder.makeMenu())
        let groups = menu.children.compactMap { $0 as? UIMenu }
        XCTAssertEqual(groups.count, 2, "two groups: the empty ones drop out")
        XCTAssertTrue(groups.allSatisfy { $0.options.contains(.displayInline) })
        XCTAssertEqual(groups.map { $0.children.compactMap { ($0 as? UIAction)?.title } }, [["A", "B"], ["C"]])

        let config = UIContextMenuConfiguration(identifier: "x" as NSString, previewProvider: nil, actionProvider: nil)
        let preview = try XCTUnwrap(binder.contextMenuInteraction(interaction, configuration: config, highlightPreviewForItemWithIdentifier: "x" as NSString))
        let bounds = try XCTUnwrap(preview.parameters.visiblePath?.bounds)
        XCTAssertEqual(bounds.width, view.bounds.width + 24, accuracy: 0.5)
        XCTAssertEqual(bounds.minX, -12, accuracy: 0.5)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        preview.parameters.backgroundColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        XCTAssertEqual(red, 1, accuracy: 0.01)
        XCTAssertEqual(green, 0, accuracy: 0.01)

        let decoded = try JSONDecoder().decode(DSL.Model.ContextMenu.self, from: Data(#"{ "preview": { "insets": 8 }, "items": [] }"#.utf8))
        XCTAssertNil(decoded.preview)
        XCTAssertEqual(decoded.platter?.insets, 8)
    }
}
