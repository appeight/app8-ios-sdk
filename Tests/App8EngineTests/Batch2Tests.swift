import XCTest
import UIKit
@testable import App8Engine

/// Second batch of 0.7.27: scroll to an item, popup height from its content,
/// dimming as a material, the page control look, live constraint constants,
/// permissions, the web flow with a return and live sources, and the fixes
/// that came with them.
@MainActor
final class Batch2Tests: XCTestCase {

    private func all(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(all) }

    private func render(_ json: String, store: VariableStore, harness: RenderHarness) throws {
        let component = try JSONDecoder().decode(DSL.Model.Component.Any.self, from: Data(json.utf8))
        harness.service.renderComponent(component, superview: harness.superview, parentPath: nil, parentVariableStore: store)
        harness.superview.layoutIfNeeded()
    }

    private func labelFrame(_ text: String, in harness: RenderHarness) -> CGRect? {
        all(harness.superview).compactMap { $0 as? UILabel }
            .first { $0.text == text && $0.window != nil }
            .map { $0.convert($0.bounds, to: harness.superview) }
    }

    // MARK: - 1. Scroll to an item

    private static func list(horizontal: Bool, count: Int, scroll: String) -> String {
        let layout = horizontal
            ? #""layout": { "type": "horizontal", "itemWidth": 80, "itemHeight": 36, "itemSpacing": 8, "contentInsets": { "left": 16, "right": 16 } }"#
            : #""layout": { "type": "vertical", "itemHeight": 50, "contentInsets": { "top": 10, "bottom": 10 } }"#
        return """
        { "type": "view", "id": "railRoot", "content": { "layout": { "width": 390, "height": 844 }, "children": [{
          "type": "collection", "id": "rail",
          "content": {
            "properties": { "data": "{{items}}", \(layout), "scrollToItem": \(scroll) },
            "layout": { "top": 0, "leading": 0, "width": 390, "height": \(horizontal ? 36 : 400) },
            "template": { "id": "cell", "type": "view", "content": { "children": [
              { "type": "label", "id": "name", "content": { "properties": { "text": "{{item.id}}" }, "layout": { "top": 0, "leading": 0 } } }
            ] } }
          }
        }] } }
        """
    }

    private func store(count: Int, prefix: String, selected: String) throws -> VariableStore {
        let store = VariableStore()
        let items = (0..<count).map { ["id": "\(prefix)\($0)"] }
        try store.defineVariable(name: "items", definition: VariableDefinition(type: .array, initialValue: items))
        try store.defineVariable(name: "sel", definition: VariableDefinition(type: .string, initialValue: selected))
        return store
    }

    func testScrollToItemCentresTheItemOnFirstLayoutAndFollowsChanges() throws {
        let harness = RenderHarness()
        let store = try store(count: 12, prefix: "d", selected: "d6")
        try render(Self.list(horizontal: true, count: 12, scroll: #"{ "id": "{{sel}}" }"#), store: store, harness: harness)
        harness.drain(0.3)
        let cv = try XCTUnwrap(all(harness.superview).compactMap { $0 as? UICollectionView }.first)
        let six = try XCTUnwrap(labelFrame("d6", in: harness), "item 6 is on screen")
        XCTAssertEqual(six.minX, 195 - 40, accuracy: 1, "the item's middle (80 wide) at the rail's middle")
        try store.setValue(name: "sel", value: "d0")
        harness.drain(0.8)
        let zero = try XCTUnwrap(labelFrame("d0", in: harness))
        XCTAssertEqual(zero.minX, 16, accuracy: 1, "the first item cannot be centred: the rail rests at its start")
        try store.setValue(name: "sel", value: "d11")
        harness.drain(0.8)
        let last = try XCTUnwrap(labelFrame("d11", in: harness))
        XCTAssertEqual(last.minX + 80, 390 - 16, accuracy: 1, "the last one rests at the end inset")
        try store.setValue(name: "sel", value: "nope")
        harness.drain(0.5)
        XCTAssertNotNil(labelFrame("d11", in: harness), "an id that matches nothing does nothing")
    }

    func testScrollToItemOnAVerticalListAtStartAndVisible() throws {
        let harness = RenderHarness()
        let store = try store(count: 30, prefix: "r", selected: "r20")
        try render(Self.list(horizontal: false, count: 30, scroll: #"{ "id": "{{sel}}", "position": "start", "animated": false }"#), store: store, harness: harness)
        harness.drain(0.3)
        let top = try XCTUnwrap(all(harness.superview).compactMap { $0 as? UICollectionView }.first).adjustedContentInset.top
        let row = try XCTUnwrap(labelFrame("r20", in: harness))
        XCTAssertEqual(row.minY, top, accuracy: 1, "at the top inset (the safe area and the content inset)")
        try store.setValue(name: "sel", value: "r22")
        harness.drain(0.3)
        XCTAssertEqual(try XCTUnwrap(labelFrame("r22", in: harness)).minY, top, accuracy: 1)
    }

    func testScrollToItemVisibleMovesTheLeast() throws {
        let harness = RenderHarness()
        let store = try store(count: 30, prefix: "r", selected: "r2")
        try render(Self.list(horizontal: false, count: 30, scroll: #"{ "id": "{{sel}}", "position": "visible", "animated": false }"#), store: store, harness: harness)
        harness.drain(0.3)
        let cv = try XCTUnwrap(all(harness.superview).compactMap { $0 as? UICollectionView }.first)
        XCTAssertEqual(try XCTUnwrap(labelFrame("r0", in: harness)).minY, cv.adjustedContentInset.top, accuracy: 1, "already shown: no scroll")
        try store.setValue(name: "sel", value: "r15")
        harness.drain(0.3)
        XCTAssertEqual(try XCTUnwrap(labelFrame("r15", in: harness)).minY + 50, 400 - cv.adjustedContentInset.bottom, accuracy: 1, "brought in at the bottom inset")
    }

    func testScrollToItemSectionPutsTheSectionAtTheTop() throws {
        let harness = RenderHarness()
        let store = VariableStore()
        try store.defineVariable(name: "early", definition: VariableDefinition(type: .array, initialValue: (0..<20).map { ["id": "e\($0)"] }))
        try store.defineVariable(name: "late", definition: VariableDefinition(type: .array, initialValue: (0..<10).map { ["id": "l\($0)"] }))
        let json = """
        { "type": "view", "id": "root", "content": { "layout": { "width": 390, "height": 844 }, "children": [{
          "type": "collection", "id": "agenda",
          "content": {
            "properties": {
              "sectionDefinitions": [{ "key": "early", "data": "{{early}}" }, { "key": "late", "data": "{{late}}" }],
              "layout": { "type": "vertical", "itemHeight": 50 },
              "scrollToItem": { "section": "late", "position": "start" }
            },
            "layout": { "top": 0, "leading": 0, "width": 390, "height": 400 },
            "template": { "id": "cell", "type": "view", "content": { "children": [
              { "type": "label", "id": "name", "content": { "properties": { "text": "{{item.id}}" }, "layout": { "top": 0, "leading": 0 } } }
            ] } }
          }
        }] } }
        """
        try render(json, store: store, harness: harness)
        harness.drain(0.3)
        let cv = try XCTUnwrap(all(harness.superview).compactMap { $0 as? UICollectionView }.first)
        XCTAssertEqual(try XCTUnwrap(labelFrame("l0", in: harness)).minY, cv.adjustedContentInset.top, accuracy: 1, "the section's first row at the top")
    }

    func testScrollToItemOffsetAndLenientDecoding() throws {
        typealias C = CCollectionView
        XCTAssertEqual(C.scrollToItemOffset(start: 456, end: 536, current: 0, view: 390, before: 16, after: 16, lowest: 0, highest: 520, position: .center), 301)
        XCTAssertEqual(C.scrollToItemOffset(start: 16, end: 96, current: 0, view: 390, before: 16, after: 16, lowest: 0, highest: 520, position: .center), 0)
        XCTAssertEqual(C.scrollToItemOffset(start: 456, end: 536, current: 0, view: 390, before: 16, after: 16, lowest: 0, highest: 520, position: .start), 440)
        let spec = try JSONDecoder().decode(DSL.Model.Component.Collection.ScrollToItem.self, from: Data(#"{ "id": 7, "position": "middle", "animated": "x" }"#.utf8))
        XCTAssertEqual(spec.id, "7")
        XCTAssertEqual(spec.position, .center)
        XCTAssertTrue(spec.animated)
        let wrong = try JSONDecoder().decode(DSL.Model.Component.Collection.ScrollToItem.self, from: Data(#""d1""#.utf8))
        XCTAssertNil(wrong.id)
    }
}
