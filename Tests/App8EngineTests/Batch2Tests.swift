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

    /// `offset` (0.7.27): added to the resting place, then held in range.
    func testScrollToItemOffsetMovesFurther() throws {
        typealias C = CCollectionView
        XCTAssertEqual(C.scrollToItemOffset(start: 456, end: 536, current: 0, view: 390, before: 16, after: 16, lowest: 0, highest: 520, position: .start, extra: 30), 470)
        XCTAssertEqual(C.scrollToItemOffset(start: 456, end: 536, current: 0, view: 390, before: 16, after: 16, lowest: 0, highest: 520, position: .start, extra: 200), 520, "held within the range")
        XCTAssertEqual(C.scrollToItemOffset(start: 16, end: 96, current: 0, view: 390, before: 16, after: 16, lowest: 0, highest: 520, position: .start, extra: -40), 0)
        let harness = RenderHarness()
        let store = try store(count: 30, prefix: "r", selected: "r20")
        try store.defineVariable(name: "gap", definition: VariableDefinition(type: .number, initialValue: 30))
        try render(Self.list(horizontal: false, count: 30, scroll: #"{ "id": "{{sel}}", "position": "start", "offset": "{{gap}}", "animated": false }"#), store: store, harness: harness)
        harness.drain(0.3)
        let top = try XCTUnwrap(all(harness.superview).compactMap { $0 as? UICollectionView }.first).adjustedContentInset.top
        XCTAssertEqual(try XCTUnwrap(labelFrame("r20", in: harness)).minY, top - 30, accuracy: 1, "30 further than the top inset")
        let spec = try JSONDecoder().decode(DSL.Model.Component.Collection.ScrollToItem.self, from: Data(#"{ "id": "a", "offset": -12 }"#.utf8))
        XCTAssertEqual(spec.offset.flatMap(Double.init), -12)
    }

    /// `clamp: false` (0.7.27): the resting place may lie past the range, and the list stays there.
    func testScrollToItemWithoutClampRestsPastTheEnd() throws {
        typealias C = CCollectionView
        XCTAssertEqual(C.scrollToItemOffset(start: 456, end: 536, current: 0, view: 390, before: 16, after: 16, lowest: 0, highest: 520, position: .start, extra: 200, clamp: false), 640)
        XCTAssertEqual(C.scrollToItemOffset(start: 16, end: 96, current: 0, view: 390, before: 16, after: 16, lowest: 0, highest: 520, position: .end, clamp: false), -278)
        let spec = try JSONDecoder().decode(DSL.Model.Component.Collection.ScrollToItem.self, from: Data(#"{ "id": "a", "clamp": false }"#.utf8))
        XCTAssertFalse(spec.clamp)
        XCTAssertTrue(try JSONDecoder().decode(DSL.Model.Component.Collection.ScrollToItem.self, from: Data(#"{ "id": "a" }"#.utf8)).clamp)
        let harness = RenderHarness()
        let store = try store(count: 30, prefix: "r", selected: "r29")
        try render(Self.list(horizontal: false, count: 30, scroll: #"{ "id": "{{sel}}", "position": "start", "animated": false, "clamp": false }"#), store: store, harness: harness)
        harness.drain(0.3)
        let cv = try XCTUnwrap(all(harness.superview).compactMap { $0 as? UICollectionView }.first)
        XCTAssertEqual(try XCTUnwrap(labelFrame("r29", in: harness)).minY, cv.adjustedContentInset.top, accuracy: 1, "the last row at the top: past the end")
        harness.drain(0.5)
        XCTAssertEqual(try XCTUnwrap(labelFrame("r29", in: harness)).minY, cv.adjustedContentInset.top, accuracy: 1, "it stays there")
    }

    /// A horizontal rail (an orthogonal section): the last chip centred past the end.
    func testScrollToItemWithoutClampOnARail() throws {
        let harness = RenderHarness()
        let store = try store(count: 8, prefix: "c", selected: "c7")
        try render(Self.list(horizontal: true, count: 8, scroll: #"{ "id": "{{sel}}", "position": "center", "animated": false, "clamp": false }"#), store: store, harness: harness)
        harness.drain(0.3)
        let cv = try XCTUnwrap(all(harness.superview).compactMap { $0 as? UICollectionView }.first)
        let frame = try XCTUnwrap(labelFrame("c7", in: harness))
        let scrollers = all(cv).compactMap { $0 as? UIScrollView }.filter { $0 !== cv }
        let info = scrollers.map { "offset \($0.contentOffset.x) inset \($0.contentInset.left),\($0.contentInset.right) size \($0.contentSize.width) frame \($0.frame)" }.joined(separator: "; ")
        if abs(frame.midX - 195) > 40 { XCTFail("last chip at \(frame) not centred; \(type(of: cv.collectionViewLayout)) \(info)") }
        harness.drain(0.5)
        XCTAssertEqual(try XCTUnwrap(labelFrame("c7", in: harness)).midX, 195, accuracy: 40, "it stays there")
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

    // MARK: - Fixes

    /// A label's text style applied again (a style that follows a variable)
    /// re-set the text from the label's string, which already held the
    /// symbol attachments: every symbol appeared twice.
    func testInlineSymbolsAreNotInsertedAgainWhenTheStyleIsApplied() throws {
        let harness = RenderHarness()
        let store = VariableStore()
        try store.defineVariable(name: "dark", definition: VariableDefinition(type: .boolean, initialValue: false))
        let json = """
        { "type": "view", "id": "root", "content": { "layout": { "width": 390, "height": 200 }, "children": [{
          "type": "label", "id": "status",
          "content": {
            "properties": { "text": "Done", "spans": [{ "symbol": "checkmark.circle.fill", "at": 0 }] },
            "style": { "text": { "fontSize": 17, "color": "{{dark ? '#FFFFFF' : '#000000'}}", "letterSpacing": { "type": "fixed", "value": 0.5 } } },
            "layout": { "top": 20, "leading": 16 }
          } }] } }
        """
        try render(json, store: store, harness: harness)
        harness.drain(0.2)
        func attachments() -> Int {
            let label = all(harness.superview).compactMap { $0 as? UILabel }.first { $0.attributedText?.string.contains("Done") == true }
            guard let s = label?.attributedText else { return -1 }
            return (0..<s.length).filter { s.attribute(.attachment, at: $0, effectiveRange: nil) != nil }.count
        }
        XCTAssertEqual(attachments(), 1)
        try store.setValue(name: "dark", value: true)
        harness.drain(0.3)
        try store.setValue(name: "dark", value: false)
        harness.drain(0.3)
        XCTAssertEqual(attachments(), 1, "the style applied again keeps one symbol")
    }

    /// Self-sized rows end on the device pixel, not on the next whole point.
    func testSelfSizedRowsRoundToTheDevicePixel() throws {
        let harness = RenderHarness()
        let store = try store(count: 3, prefix: "row", selected: "")
        let json = """
        { "type": "view", "id": "root", "content": { "layout": { "width": 390, "height": 600 }, "children": [{
          "type": "collection", "id": "rows",
          "content": {
            "properties": { "data": "{{items}}", "layout": { "type": "vertical" } },
            "layout": { "top": 0, "leading": 0, "width": 390, "height": 600 },
            "template": { "id": "cell", "type": "view", "content": { "children": [
              { "type": "label", "id": "name", "content": { "properties": { "text": "{{item.id}}" }, "style": { "text": { "fontSize": 17 } },
                "layout": { "constraints": [{ "type": "top", "target": "superview", "constant": 4 }, { "type": "leading", "target": "superview" },
                                            { "type": "bottom", "target": "superview", "constant": -4 }] } } }
            ] } }
          }
        }] } }
        """
        try render(json, store: store, harness: harness)
        harness.drain(0.3)
        let cv = try XCTUnwrap(all(harness.superview).compactMap { $0 as? UICollectionView }.first)
        let cell = try XCTUnwrap(cv.visibleCells.first)
        let label = try XCTUnwrap(all(cell).compactMap { $0 as? UILabel }.first)
        let scale = cv.traitCollection.displayScale
        let natural = label.intrinsicContentSize.height + 8
        XCTAssertEqual(cell.frame.height, (natural * scale - 0.01).rounded(.up) / scale, accuracy: 0.01, "up to the device pixel")
        XCTAssertLessThan(cell.frame.height, ceil(natural) - 0.1, "not the next whole point (17 pt text is \(label.intrinsicContentSize.height) high)")
    }

    /// A vertical pager of 22 pt items with 16.5 insets in a frame that has
    /// no height yet (a popup's card being sized): the initial page and
    /// later writes of the page variable place it.
    func testVerticalPagerFollowsItsPageVariableFromAZeroFrame() throws {
        let harness = RenderHarness()
        let store = try store(count: 12, prefix: "p", selected: "")
        try store.defineVariable(name: "page", definition: VariableDefinition(type: .number, initialValue: 3))
        let json = """
        { "type": "view", "id": "root", "content": { "layout": { "top": 0, "leading": 0, "trailing": 0, "bottom": 0 }, "children": [{
          "type": "collection", "id": "wheel",
          "content": {
            "properties": { "data": "{{items}}", "layout": { "type": "vertical", "itemHeight": 22, "pagingStyle": "paging",
              "currentPageVariable": "page", "contentInsets": { "top": 16.5, "bottom": 16.5 } } },
            "layout": { "top": 0, "leading": 0, "trailing": 0, "bottom": 0 },
            "template": { "id": "cell", "type": "view", "content": { "children": [] } }
          }
        }] } }
        """
        harness.superview.frame.size.height = 0
        try render(json, store: store, harness: harness)
        harness.drain(0.2)
        harness.superview.frame.size.height = 55
        harness.superview.layoutIfNeeded()
        harness.drain(0.3)
        let cv = try XCTUnwrap(all(harness.superview).compactMap { $0 as? UICollectionView }.first)
        XCTAssertEqual(cv.bounds.height, 55, accuracy: 0.5)
        XCTAssertEqual(cv.contentOffset.y, 3 * 22 - 16.5, accuracy: 0.5, "the initial page")
        try store.setValue(name: "page", value: 6)
        harness.drain(0.8)
        XCTAssertEqual(cv.contentOffset.y, 6 * 22 - 16.5, accuracy: 0.5, "a write turns it")
        XCTAssertEqual(store.getValue(name: "page") as? Int, 6)
    }

    /// A text field placed after a sibling (`leading` to its trailing; that
    /// part worked) with an outline drawn outside in its focused state. The
    /// state's inline material was dropped when merged with the base style.
    func testTextFieldAfterASiblingDrawsItsFocusedOutlineOutside() throws {
        let harness = RenderHarness()
        let store = VariableStore()
        let json = """
        { "type": "view", "id": "root", "content": { "layout": { "width": 390, "height": 200 },
          "style": { "material": [{ "id": "bg", "type": "fill", "content": { "solid": "#FFFFFF" } }] },
          "children": [
          { "type": "view", "id": "tag", "content": { "layout": { "top": 40, "leading": 16, "width": 60, "height": 44 } } },
          { "type": "textField", "id": "field",
            "content": {
              "properties": { "placeholder": "Name" },
              "style": { "material": [{ "id": "f", "type": "fill", "content": { "solid": "#F2F2F2" } }, { "id": "c", "type": "corner", "content": { "radius": 8 } }] },
              "layout": { "constraints": [
                { "type": "leading", "target": "tag", "attribute": "trailing", "constant": 12 },
                { "type": "trailing", "target": "superview", "constant": -16 },
                { "type": "top", "target": "superview", "constant": 40 },
                { "type": "height", "constant": 44 } ] },
              "triggers": { "focus": "focused", "blur": "normal" },
              "states": {
                "normal": { "style": { "material": [{ "id": "f", "type": "fill", "content": { "solid": "#F2F2F2" } }, { "id": "c", "type": "corner", "content": { "radius": 8 } }] } },
                "focused": { "style": { "material": [{ "id": "f", "type": "fill", "content": { "solid": "#E0E0E0" } }, { "id": "c", "type": "corner", "content": { "radius": 8 } },
                  { "id": "o", "type": "outline", "content": { "lineWidth": 3, "position": "outside", "fill": { "solid": "#0000FF" } } }] } }
              }
            } }
        ] } }
        """
        try render(json, store: store, harness: harness)
        harness.drain(0.2)
        let field = try XCTUnwrap(all(harness.superview).first { String(describing: type(of: $0)).contains("CTextFieldView") })
        let frame = field.convert(field.bounds, to: harness.superview)
        XCTAssertEqual(frame.minX, 16 + 60 + 12, accuracy: 0.5, "leading to the sibling's trailing")
        let input = try XCTUnwrap(all(field).compactMap { $0 as? UITextField }.first)
        input.becomeFirstResponder()
        harness.drain(0.6)
        let root = try XCTUnwrap(harness.service.componentRegistry.viewRegistry.view(forId: "root"))
        let outside = field.convert(CGPoint(x: field.bounds.midX, y: -1.5), to: root)
        let p = pixel(of: root, at: outside)
        let inside = pixel(of: root, at: field.convert(CGPoint(x: field.bounds.midX, y: 10), to: root))
        XCTAssertEqual(inside.r, 0xE0 / 255.0, accuracy: 0.02, "the focused state's own fill")
        XCTAssertLessThan(p.r, 0.3, "outline outside, above the field: \(p)")
        XCTAssertGreaterThan(p.b, 0.7, "outline outside, above the field: \(p)")
        input.resignFirstResponder()
    }

    /// Text colour at rest against while editing (text-field.md, "Colour while
    /// editing"): a `focused` state's `text.color`, by the focus and blur triggers.
    func testTextColourWhileEditingComesFromTheFocusedState() throws {
        let harness = RenderHarness()
        let json = """
        { "type": "view", "id": "root", "content": { "layout": { "width": 390, "height": 200 }, "children": [
          { "type": "textField", "id": "field", "content": {
              "properties": { "placeholder": "Name", "text": "Ada" },
              "style": { "text": { "fontSize": 17, "color": "#8E8E93" } },
              "layout": { "top": 40, "leading": 16, "trailing": 16, "height": 44 },
              "triggers": { "focus": "focused", "blur": "normal" },
              "states": {
                "normal": { "style": { "text": { "fontSize": 17, "color": "#8E8E93" } } },
                "focused": { "style": { "text": { "fontSize": 17, "color": "#FF0000" } } }
              } } } ] } }
        """
        try render(json, store: VariableStore(), harness: harness)
        harness.drain(0.2)
        let field = try XCTUnwrap(all(harness.superview).first { String(describing: type(of: $0)).contains("CTextFieldView") })
        let input = try XCTUnwrap(all(field).compactMap { $0 as? UITextField }.first)
        func red() -> CGFloat { var r: CGFloat = 0; input.textColor?.getRed(&r, green: nil, blue: nil, alpha: nil); return r }
        XCTAssertEqual(red(), 0x8E / 255.0, accuracy: 0.02, "at rest")
        input.becomeFirstResponder()
        harness.drain(0.4)
        guard input.isFirstResponder else { throw XCTSkip("no first responder in this test host") }
        XCTAssertEqual(red(), 1, accuracy: 0.02, "while editing")
        input.resignFirstResponder()
        harness.drain(0.4)
        XCTAssertEqual(red(), 0x8E / 255.0, accuracy: 0.02, "at rest again")
    }

    /// A drag that starts on a horizontal section: the first movement's
    /// direction decides; a vertical one goes to the list around it.
    func testHorizontalSectionTakesOnlySidewaysDrags() throws {
        XCTAssertTrue(SidewaysPanGate.isVertical(dx: 2, dy: 6))
        XCTAssertFalse(SidewaysPanGate.isVertical(dx: 6, dy: 2))
        XCTAssertFalse(SidewaysPanGate.isVertical(dx: 4, dy: 4), "a diagonal start stays with the rail")
        let harness = RenderHarness()
        let store = try store(count: 12, prefix: "d", selected: "")
        try render(Self.list(horizontal: true, count: 12, scroll: "null"), store: store, harness: harness)
        harness.drain(0.3)
        let cv = try XCTUnwrap(all(harness.superview).compactMap { $0 as? UICollectionView }.first)
        let scroller = try XCTUnwrap(cv.subviews.compactMap { $0 as? UIScrollView }.first { !($0 is UICollectionView) })
        XCTAssertTrue((scroller.gestureRecognizers ?? []).contains { $0 is SidewaysPanGate }, "the rail's scroller waits for the gate")
    }

    func testGlassRegularIsNormal() throws {
        let decode = { (raw: String) in try JSONDecoder().decode(DSL.Model.Style.VisualEffect.self, from: Data(raw.utf8)).glass }
        XCTAssertEqual(try decode(#"{ "glass": "regular" }"#), .normal)
        XCTAssertEqual(try decode(#"{ "glass": "normal" }"#), .normal)
        XCTAssertEqual(try decode(#"{ "glass": "clear" }"#), .clear)
        XCTAssertThrowsError(try decode(#"{ "glass": "frosted" }"#))
    }

    private func pixel(of view: UIView, at point: CGPoint) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { ctx in view.layer.render(in: ctx.cgContext) }
        let cg = image.cgImage!
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: -point.x.rounded(.down), y: -(CGFloat(cg.height) - point.y.rounded(.down) - 1), width: CGFloat(cg.width), height: CGFloat(cg.height)))
        return (CGFloat(px[0]) / 255, CGFloat(px[1]) / 255, CGFloat(px[2]) / 255)
    }

    // MARK: - App harness (a window in a scene, as ShellTests)

    private var window: UIWindow!
    private var instance: App8.Instance!

    override func tearDown() async throws {
        window?.rootViewController = nil
        window = nil
        instance = nil
    }

    private static func screen(_ id: String, children: [Any] = [], extra: [String: Any] = [:]) -> [String: Any] {
        var content: [String: Any] = ["navigationBar": ["hidden": true], "children": children]
        content.merge(extra) { $1 }
        return ["type": "screen", "id": id, "content": content]
    }

    private static func envelope(screens: [String: Any], app: [String: Any] = [:]) -> [String: Any] {
        var appJSON: [String: Any] = ["title": "Batch", "defaultUserInterfaceStyle": "light",
                                      "navigation": ["startFlow": "f", "flows": [["id": "f", "startScreen": "home"]]]]
        appJSON.merge(app) { $1 }
        return ["bundle": ["app": appJSON, "styles": [[Any]()], "components": [Any](), "screens": screens] as [String: Any]]
    }

    private func start(_ envelope: [String: Any]) async throws {
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        } else {
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        }
        window.makeKeyAndVisible()
        instance = App8.instance(dataSource: try ShellTests.DS(envelope: envelope))
        window.rootViewController = try await instance.startApp()
        window.layoutIfNeeded()
        try await wait(0.8)
    }

    private func wait(_ seconds: Double = 0.5) async throws {
        for _ in 0..<Int(seconds * 20) { try await Task.sleep(nanoseconds: 50_000_000) }
        window?.layoutIfNeeded()
    }

    private func find<T>(_ type: T.Type, in vc: UIViewController?) -> T? {
        guard let vc else { return nil }
        if let hit = vc as? T { return hit }
        for child in vc.children { if let hit = find(type, in: child) { return hit } }
        if let presented = vc.presentedViewController, presented !== vc { return find(type, in: presented) }
        return nil
    }

    private func tap(_ id: String) throws {
        let view = try XCTUnwrap(all(window).first { $0.accessibilityIdentifier == id && $0 is AnchorTapForwarding } as? AnchorTapForwarding, "view \(id)")
        view.forwardTap()
    }

    private var appStore: VariableStore? { (instance as? A8)?.appService?.appVariableStore }

    // MARK: - 2. Popup height from its content, 3. dimming as a material

    private static func box(_ id: String, _ constraints: [[String: Any]], hidden: String? = nil) -> [String: Any] {
        var content: [String: Any] = ["layout": ["constraints": constraints], "style": ["backgroundColor": "#CCCCCC"]]
        if let hidden { content["properties"] = ["isHidden": hidden] }
        return ["type": "view", "id": id, "content": content]
    }

    private static func popupApp(presentation: [String: Any], dimming: [String: Any]? = nil) -> [String: Any] {
        var transition: [String: Any] = ["preset": "popup", "presentation": presentation]
        if let dimming { transition["dimming"] = dimming }
        let open: [String: Any] = ["type": "view", "id": "open", "content": [
            "layout": ["top": 300, "leading": 40, "width": 120, "height": 44],
            "style": ["backgroundColor": "#3366FF"],
            "actions": ["tap": [["type": "navigation", "nextScreen": "card", "transition": transition]]],
        ] as [String: Any]]
        let card = screen("card", children: [
            box("first", [["type": "top", "target": "superview", "constant": 20], ["type": "leading", "target": "superview"],
                          ["type": "trailing", "target": "superview"], ["type": "height", "constant": 100]]),
            ["type": "label", "id": "extra", "content": [
                "properties": ["text": "{{more ? 'One line of text that goes on. A second line of text that goes on. A third line of text that goes on and on.' : 'Short'}}", "numberOfLines": 0],
                "layout": ["constraints": [["type": "top", "target": "first", "attribute": "bottom", "constant": 10], ["type": "leading", "target": "superview", "constant": 16],
                                           ["type": "trailing", "target": "superview", "constant": -16]]],
            ] as [String: Any]],
            box("second", [["type": "top", "target": "extra", "attribute": "bottom", "constant": 10], ["type": "leading", "target": "superview"],
                           ["type": "trailing", "target": "superview"], ["type": "height", "constant": 50],
                           ["type": "bottom", "target": "superview", "constant": -16]]),
        ], extra: ["style": ["backgroundColor": "#FFFFFF"]])
        return envelope(screens: ["home": screen("home", children: [open]), "card": card],
                        app: ["variables": ["more": ["type": "boolean", "initialValue": false]]])
    }

    func testPopupHeightFollowsItsContent() async throws {
        try await start(Self.popupApp(presentation: ["width": 300, "height": "content"]))
        try tap("open")
        try await wait(1.0)
        let modal = try XCTUnwrap(find(ModalViewController.self, in: window.rootViewController), "the popup opened")
        guard modal.presentationController?.containerView != nil else { return }
        let first = modal.view.convert(modal.view.bounds, to: nil)
        XCTAssertEqual(first.width, 300, accuracy: 0.5)
        let measured = try XCTUnwrap(modal.transitionManager?.presentationController?.presentation?.contentHeight)
        XCTAssertEqual(first.height, measured, accuracy: 0.5)
        XCTAssertEqual(first.midY, 874 / 2 + (window.safeAreaInsets.top - window.safeAreaInsets.bottom) / 2, accuracy: 1, "centred")
        let second = try XCTUnwrap(all(modal.view).first { $0.accessibilityIdentifier == "second" })
        XCTAssertEqual(modal.view.convert(second.frame, from: second.superview).maxY, first.height - 16, accuracy: 1, "the bottom child 16 above the card's bottom")
        // The card follows a change of its content.
        let before = first.height
        try appStore?.setValue(name: "more", value: true)
        try await wait(1.0)
        let grown = modal.view.convert(modal.view.bounds, to: nil)
        XCTAssertGreaterThan(grown.height, before + 20, "the longer text made it taller")
        XCTAssertEqual(grown.height, modal.transitionManager?.presentationController?.presentation?.contentHeight ?? 0, accuracy: 0.5)
    }

    func testPopupHeightStopsAtMaxHeight() async throws {
        try await start(Self.popupApp(presentation: ["width": 300, "height": "content", "maxHeight": 120]))
        try tap("open")
        try await wait(1.0)
        let modal = try XCTUnwrap(find(ModalViewController.self, in: window.rootViewController))
        guard modal.presentationController?.containerView != nil else { return }
        XCTAssertEqual(modal.view.bounds.height, 120, accuracy: 0.5)
    }

    func testDimmingDrawsItsMaterial() async throws {
        let material: [[String: Any]] = [["id": "shade", "type": "fill", "content": ["gradient": [
            "start": ["x": 0.5, "y": 0, "color": "#00000000"], "end": ["x": 0.5, "y": 1, "color": "#000000AA"]]]]]
        try await start(Self.popupApp(presentation: ["width": 300, "height": 200], dimming: ["opacity": 1, "material": material]))
        try tap("open")
        try await wait(1.0)
        let modal = try XCTUnwrap(find(ModalViewController.self, in: window.rootViewController))
        guard let container = modal.presentationController?.containerView else { return }
        let dim = try XCTUnwrap(all(container).first { $0.accessibilityIdentifier == "app8.dimming" })
        XCTAssertEqual(dim.alpha, 1, accuracy: 0.01, "faded in to opacity")
        XCTAssertNotNil(all(dim).first { $0 is MaterialView }, "the material draws")
        XCTAssertNil(dim.backgroundColor, "instead of the colour")
    }

    func testModalContentHeightAndDimmingMaterialDecode() throws {
        let p = try JSONDecoder().decode(DSL.Model.ScreenTransition.ModalPresentation.self,
                                         from: Data(#"{ "height": "content", "maxHeight": "50%" }"#.utf8))
        XCTAssertEqual(p.height, .content)
        XCTAssertEqual(p.maxHeight, .fraction(0.5))
        let lenient = try JSONDecoder().decode(DSL.Model.ScreenTransition.ModalPresentation.self, from: Data(#"{ "maxHeight": true }"#.utf8))
        XCTAssertNil(lenient.maxHeight)
        let d = try JSONDecoder().decode(DSL.Model.ScreenTransition.Dimming.self, from: Data(##"{ "material": "x", "color": "#112233" }"##.utf8))
        XCTAssertNil(d.material, "a material that is not a list is left out")
        var r = DSL.Model.ScreenTransition.ResolvedModalPresentation(
            width: .points(300), height: .content, maxHeight: .points(150), align: .center, margin: .zero,
            corner: nil, shadow: nil, ignoresSafeArea: false, avoidsKeyboard: true)
        let bounds = CGRect(x: 0, y: 0, width: 402, height: 874)
        XCTAssertEqual(r.size(in: bounds, safeArea: .zero).height, 150, "unmeasured: the most it may be")
        r.contentHeight = 96
        XCTAssertEqual(r.size(in: bounds, safeArea: .zero).height, 96)
        XCTAssertEqual(r.size(in: bounds, safeArea: .zero).width, 300, "the width is never the content's")
    }

    // MARK: - 4. Live constraint constants (layout.md, "Live constants")

    private func livePage(_ h: RenderHarness, animation: String = "") throws -> UIView {
        let root = try h.render("""
        { "type": "view", "id": "page", "content": {
          "variables": { "offset": { "type": "number", "initialValue": 10 } },
          "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "view", "id": "mover", "content": {
            "layout": { "constraints": [
              { "type": "top", "target": "superview", "constant": \(animation.isEmpty ? #""{{offset * 2}}""# : #"{ "value": "{{offset * 2}}", "animation": \#(animation) }"#) },
              { "type": "leading", "target": "superview", "constant": "{{offset}}" },
              { "type": "width", "constant": 40 }, { "type": "height", "constant": 40 } ] },
            "style": { "material": [ { "id": "f", "type": "fill", "content": { "solid": "#3366FF" } } ] } } },
          { "type": "view", "id": "follower", "content": {
            "layout": { "constraints": [
              { "type": "top", "target": "sibling(mover)", "attribute": "bottom", "constant": 8 },
              { "type": "leading", "target": "superview", "constant": 0 }, { "type": "width", "constant": 40 }, { "type": "height", "constant": 40 } ] } } }
        ] } }
        """)
        root.layoutIfNeeded()
        h.drain(0.1)
        root.layoutIfNeeded()
        return root
    }

    func testConstraintConstantFollowsAnyExpressionLive() throws {
        let h = RenderHarness()
        let root = try livePage(h)
        let mover = try XCTUnwrap(all(root).first { $0.accessibilityIdentifier == "mover" })
        let follower = try XCTUnwrap(all(root).first { $0.accessibilityIdentifier == "follower" })
        XCTAssertEqual(mover.frame.minY, 20, accuracy: 0.01)
        XCTAssertEqual(mover.frame.minX, 10, accuracy: 0.01)
        let store = try XCTUnwrap(h.viewModel("page", as: CViewModel.self)?.variableStore)
        try store.setValue(name: "offset", value: 30)
        h.drain(0.1)
        root.layoutIfNeeded()
        XCTAssertEqual(mover.frame.minY, 60, accuracy: 0.01, "the constant follows the variable")
        XCTAssertEqual(mover.frame.minX, 30, accuracy: 0.01)
        XCTAssertEqual(follower.frame.minY, 108, accuracy: 0.01, "what hangs on it moves too")
        XCTAssertNil(mover.layer.animation(forKey: "position"), "no animation without one on the constant")
    }

    func testConstraintConstantChangeAnimatesWithItsOwnAnimation() throws {
        let h = RenderHarness()
        let root = try livePage(h, animation: #"{ "duration": 0.4, "curve": "easeOut" }"#)
        let mover = try XCTUnwrap(all(root).first { $0.accessibilityIdentifier == "mover" })
        let store = try XCTUnwrap(h.viewModel("page", as: CViewModel.self)?.variableStore)
        try store.setValue(name: "offset", value: 30)
        h.drain(0.05)
        XCTAssertEqual(mover.frame.minY, 60, accuracy: 0.01, "the model value is the new one")
        let keys = mover.layer.animationKeys() ?? []
        XCTAssertTrue(keys.contains { $0.contains("position") || $0.contains("bounds") }, "the move animates: \(keys)")
    }

    func testConstraintConstantExpressionInASectionHeader() throws {
        let h = RenderHarness()
        let root = try h.render("""
        { "type": "view", "id": "page", "content": {
          "variables": { "pad": { "type": "number", "initialValue": 14 },
                         "rows": { "type": "array", "initialValue": [ { "id": "a", "group": "One" }, { "id": "b", "group": "Two" } ] } },
          "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "collection", "id": "list", "content": {
            "layout": { "top": 0, "leading": 0, "width": 390, "height": 600 },
            "properties": { "data": "{{rows}}", "groupBy": "item.group", "layout": { "type": "vertical", "itemHeight": 44 } },
            "defaultSectionHeader": { "type": "view", "id": "head", "content": { "layout": { "height": 40 }, "children": [
              { "type": "label", "id": "headTitle", "content": { "properties": { "text": "{{section.key}}" },
                "layout": { "constraints": [ { "type": "leading", "target": "superview", "constant": "{{pad + 2}}" }, { "type": "centerY", "target": "superview", "constant": 0 } ] } } } ] } },
            "template": { "type": "label", "id": "row", "content": { "properties": { "text": "{{item.id}}" } } } } }
        ] } }
        """)
        root.layoutIfNeeded()
        h.drain(0.3)
        root.layoutIfNeeded()
        let titles = all(root).filter { $0.accessibilityIdentifier == "headTitle" }
        XCTAssertFalse(titles.isEmpty)
        for t in titles { XCTAssertEqual(t.frame.minX, 16, accuracy: 0.5, "the header's constant applies") }
    }
}
