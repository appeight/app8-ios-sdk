//
//  Batch6Tests.swift
//  App8EngineTests
//
//  0.7.27, sixth batch: layout expressions in lists, object variables
//  without an initial value, glass that merges.
//

import XCTest
@testable import App8Engine

@MainActor
final class Batch6Tests: XCTestCase {

    private func all(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(all) }

    private func render(_ json: String, store: VariableStore, harness: RenderHarness) throws {
        let component = try JSONDecoder().decode(DSL.Model.Component.Any.self, from: Data(json.utf8))
        harness.service.renderComponent(component, superview: harness.superview, parentPath: nil, parentVariableStore: store)
        harness.superview.layoutIfNeeded()
    }

    private func view(_ id: String, in harness: RenderHarness) -> UIView? {
        all(harness.superview).first { $0.accessibilityIdentifier == id }
    }

    private func collection(_ id: String, in harness: RenderHarness) -> UICollectionView? {
        view(id, in: harness).flatMap { host in all(host).compactMap { $0 as? UICollectionView }.first }
    }

    func testContentInsetsAndItemHeightTakeExpressions() throws {
        let harness = RenderHarness()
        let store = VariableStore()
        try store.defineVariable(name: "items", definition: VariableDefinition(type: .array, initialValue: (0..<3).map { ["id": "i\($0)"] }))
        try store.defineVariable(name: "wide", definition: VariableDefinition(type: .boolean, initialValue: false))
        try render("""
        { "type": "view", "id": "root", "content": { "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "collection", "id": "rail", "content": {
            "layout": { "top": 0, "leading": 0, "width": 390, "height": 200 },
            "properties": { "data": "{{items}}", "layout": { "type": "horizontal", "itemWidth": 100, "itemHeight": "{{wide ? 150 : 80}}",
              "contentInsets": { "left": "{{wide ? 24 : 16}}", "right": 16 } } },
            "template": { "id": "t", "type": "view", "content": { "children": [] } } } }
        ] } }
        """, store: store, harness: harness)
        harness.drain(0.4)
        let rail = try XCTUnwrap(collection("rail", in: harness))
        rail.layoutIfNeeded()
        var first = try XCTUnwrap(rail.layoutAttributesForItem(at: IndexPath(item: 0, section: 0)))
        XCTAssertEqual(first.frame.height, 80, accuracy: 0.5, "itemHeight from its expression")
        XCTAssertEqual(first.frame.minX, 16, accuracy: 0.5, "left inset from its expression")
        try store.setValue(name: "wide", value: true)
        harness.drain(0.4)
        rail.layoutIfNeeded()
        first = try XCTUnwrap(rail.layoutAttributesForItem(at: IndexPath(item: 0, section: 0)))
        XCTAssertEqual(first.frame.height, 150, accuracy: 0.5, "and it follows the variable")
        XCTAssertEqual(first.frame.minX, 24, accuracy: 0.5)
    }

    func testObjectVariableWithoutInitialValueIsNull() throws {
        let variable = Variable(name: "picked", definition: VariableDefinition(type: .object))
        XCTAssertNil(variable.value)
        let list = Variable(name: "list", definition: VariableDefinition(type: .array))
        XCTAssertEqual((list.value as? [Any])?.count, 0, "other types keep their empty value")
    }

    func testGlassGroupDrawsItsDescendantsGlassTogether() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("iOS 26 glass") }
        let harness = RenderHarness()
        let glass = #"{ "id": "g", "type": "visualEffect", "content": { "glass": "normal" } }, { "id": "c", "type": "corner", "content": { "radius": "capsule" } }"#
        try render("""
        { "type": "view", "id": "root", "content": { "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "view", "id": "group", "content": {
            "layout": { "top": 100, "leading": 20, "width": 200, "height": 44 },
            "style": { "material": [ { "id": "gg", "type": "visualEffect", "content": { "glassGroup": true, "spacing": 12 } } ] },
            "children": [
              { "type": "view", "id": "a", "content": { "layout": { "leading": 0, "top": 0, "width": 44, "height": 44 }, "style": { "material": [ \(glass) ] } } },
              { "type": "view", "id": "b", "content": { "layout": { "leading": 50, "top": 0, "width": 44, "height": 44 }, "style": { "material": [ \(glass) ] } } }
            ] } }
        ] } }
        """, store: VariableStore(), harness: harness)
        harness.drain(0.3)
        harness.superview.layoutIfNeeded()
        let group = try XCTUnwrap(all(harness.superview).compactMap { $0 as? GlassGroupView }.first)
        XCTAssertTrue(group.effect is UIGlassContainerEffect)
        let members = group.contentView.subviews.compactMap { $0 as? UIVisualEffectView }
        XCTAssertEqual(members.count, 2, "both glass views are drawn by the group")
        XCTAssertTrue(members.allSatisfy { $0.effect is UIGlassEffect })
        let frames = members.map(\.frame).sorted { $0.minX < $1.minX }
        XCTAssertEqual(frames.first?.origin.x ?? -1, 0, accuracy: 0.5)
        XCTAssertEqual(frames.last?.origin.x ?? -1, 50, accuracy: 0.5)
        XCTAssertEqual(frames.last?.width ?? -1, 44, accuracy: 0.5)

        // A child moved and hidden: the group follows.
        let b = try XCTUnwrap(view("b", in: harness))
        b.transform = CGAffineTransform(translationX: 100, y: 0)
        group.place()
        XCTAssertEqual(members.map(\.frame.minX).max() ?? -1, 150, accuracy: 0.5)
        b.isHidden = true
        group.place()
        XCTAssertEqual(members.filter { !$0.isHidden }.count, 1)
    }

    /// A tinted glass keeps its tint in a group, including a tint set
    /// after the group took the glass and before it drew it.
    func testGlassGroupKeepsEachGlassTint() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("iOS 26 glass") }
        let harness = RenderHarness()
        let tinted = ##"{ "id": "g", "type": "visualEffect", "content": { "glass": "normal", "tint": "#F3E6C8CC" } }, { "id": "c", "type": "corner", "content": { "radius": "capsule" } }"##
        let plain = #"{ "id": "g", "type": "visualEffect", "content": { "glass": "normal" } }, { "id": "c", "type": "corner", "content": { "radius": "capsule" } }"#
        try render("""
        { "type": "view", "id": "root", "content": { "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "view", "id": "group", "content": {
            "layout": { "top": 100, "leading": 20, "width": 300, "height": 50 },
            "style": { "material": [ { "id": "gg", "type": "visualEffect", "content": { "glassGroup": true, "spacing": 12 } } ] },
            "children": [
              { "type": "view", "id": "a", "content": { "layout": { "leading": 0, "top": 0, "width": 120, "height": 50 }, "style": { "material": [ \(tinted) ] } } },
              { "type": "view", "id": "b", "content": { "layout": { "leading": 150, "top": 0, "width": 120, "height": 50 }, "style": { "material": [ \(plain) ] } } }
            ] } }
        ] } }
        """, store: VariableStore(), harness: harness)
        harness.drain(0.3)
        harness.superview.layoutIfNeeded()
        let group = try XCTUnwrap(all(harness.superview).compactMap { $0 as? GlassGroupView }.first)
        let members = group.contentView.subviews.compactMap { $0 as? UIVisualEffectView }.sorted { $0.frame.minX < $1.frame.minX }
        XCTAssertEqual(members.count, 2)
        let first = try XCTUnwrap(members.first?.effect as? UIGlassEffect)
        let second = try XCTUnwrap(members.last?.effect as? UIGlassEffect)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        try XCTUnwrap(first.tintColor, "the tinted glass keeps its tint in the group").getRed(&r, green: &g, blue: &b, alpha: &a)
        XCTAssertEqual(r, 0xF3 / 255, accuracy: 0.01)
        XCTAssertEqual(a, 0xCC / 255, accuracy: 0.01)
        XCTAssertNil(second.tintColor)

        // A tint set on held glass (not drawn yet) is what the group draws.
        let owner = UIView(frame: .zero)
        try XCTUnwrap(view("b", in: harness)).addSubview(owner)
        let held = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
        group.adopt(held, owner: owner)
        XCTAssertNil(held.effect, "held back until it has a size")
        MaterialView.applyTint(.red, to: held)
        XCTAssertNil(held.effect)
        owner.frame = CGRect(x: 0, y: 0, width: 40, height: 40)
        group.place()
        XCTAssertEqual((held.effect as? UIGlassEffect)?.tintColor, .red)
    }

    /// `scrollToItem` with `section` on a `groupBy` list: by a number and by a
    /// text, the target set before the data comes and after.
    private func groupedList(groupBy: String, target: String, header: Bool = true) -> String {
        let head = header ? #"""
            "defaultSectionHeader": { "id": "h", "type": "view", "content": { "layout": { "height": 30 }, "children": [
              { "type": "label", "id": "hl", "content": { "properties": { "text": "{{section.key}}" }, "layout": { "top": 0, "leading": 0 } } } ] } },
        """# : ""
        return """
        { "type": "view", "id": "root", "content": { "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "collection", "id": "days", "content": {
            "layout": { "top": 0, "leading": 0, "width": 390, "height": 400 },
            "properties": { "data": "{{rows}}", "groupBy": "\(groupBy)", "scrollToItem": { "section": "\(target)", "position": "start", "animated": false },
              "layout": { "type": "vertical", "itemHeight": 40 } },
            \(head)
            "template": { "id": "t", "type": "view", "content": { "children": [] } } } }
        ] } }
        """
    }

    private func checkGrouped(groupBy: String, target: String, value: Any, dataFirst: Bool, header: Bool = true) throws {
        let harness = RenderHarness()
        let store = VariableStore()
        let rows: [[String: Any]] = (0..<40).map { ["id": "r\($0)", "day": $0 / 5, "name": "d\($0 / 5)"] }
        try store.defineVariable(name: "rows", definition: VariableDefinition(type: .array, initialValue: dataFirst ? rows : []))
        try store.defineVariable(name: "target", definition: VariableDefinition(type: value is String ? .string : .number, initialValue: value))
        try render(groupedList(groupBy: groupBy, target: target, header: header), store: store, harness: harness)
        harness.drain(0.3)
        if !dataFirst { try store.setValue(name: "rows", value: rows); harness.drain(0.4) }
        let list = try XCTUnwrap(collection("days", in: harness))
        list.layoutIfNeeded()
        // The sixth group's header (its first row without one) at the top.
        let head = list.layoutAttributesForSupplementaryElement(ofKind: UICollectionView.elementKindSectionHeader, at: IndexPath(item: 0, section: 5))
        let top = (head?.frame.height ?? 0) > 0 ? head!.frame.minY : try XCTUnwrap(list.layoutAttributesForItem(at: IndexPath(item: 0, section: 5))).frame.minY
        XCTAssertGreaterThanOrEqual(top, 5 * 5 * 40)
        XCTAssertEqual(list.contentOffset.y + list.adjustedContentInset.top, top, accuracy: 1, "\(groupBy) dataFirst=\(dataFirst)")
    }

    func testScrollToSectionOfAGroupByList() throws {
        try checkGrouped(groupBy: "{{item.day}}", target: "{{target}}", value: 5, dataFirst: true)
        try checkGrouped(groupBy: "{{item.day}}", target: "{{target}}", value: 5, dataFirst: false)
        try checkGrouped(groupBy: "{{item.name}}", target: "{{target}}", value: "d5", dataFirst: true)
        try checkGrouped(groupBy: "{{item.name}}", target: "{{target}}", value: "d5", dataFirst: false)
        try checkGrouped(groupBy: "{{item.day}}", target: "{{target}}", value: 5.0, dataFirst: true, header: false)
        try checkGrouped(groupBy: "{{item.day}}", target: "{{target}}", value: 5.0, dataFirst: false, header: false)
    }

    /// Date functions take a number: milliseconds since 1970 (variables.md).
    func testDateFunctionsTakeMilliseconds() throws {
        let store = VariableStore()
        let eval = { (e: String) in try ExpressionEvaluator().evaluate(ExpressionParser().parse(e), context: VariableContext(store: store)) }
        XCTAssertEqual(try eval("{{addDays(1795599000000, 1)}}") as? String, "2026-11-26T09:30:00Z")
        XCTAssertEqual(try eval("{{addHours(1795599000000, 1)}}") as? String, "2026-11-25T10:30:00Z")
        XCTAssertEqual(try eval("{{daysBetween(1795599000000, '2026-11-28T09:30:00Z')}}") as? Int, 3)
        XCTAssertNotNil(try eval("{{formatDate(1795599000000, 'medium')}}") as? String)
        let flag = try eval("{{formatDate(true)}}")
        XCTAssertTrue(flag == nil || flag is NSNull, "a boolean is not a date")
    }

    /// A cell whose height comes from a view that is hidden keeps that height:
    /// outside a stack a hidden view keeps its frame (components.md, Visibility).
    func testCellKeepsTheHeightOfAHiddenView() throws {
        let harness = RenderHarness()
        let store = VariableStore()
        try store.defineVariable(name: "rows", definition: VariableDefinition(type: .array, initialValue: [["id": "a", "hide": false], ["id": "b", "hide": true]]))
        try render("""
        { "type": "view", "id": "root", "content": { "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "collection", "id": "list", "content": {
            "layout": { "top": 0, "leading": 0, "width": 390, "height": 600 },
            "properties": { "data": "{{rows}}", "layout": { "type": "vertical" } },
            "template": { "id": "t", "type": "view", "content": { "children": [
              { "type": "view", "id": "tall", "content": { "properties": { "isHidden": "{{item.hide}}" }, "layout": { "top": 0, "leading": 0, "width": 8, "height": 80, "bottom": 0 } } },
              { "type": "label", "id": "l", "content": { "properties": { "text": "{{item.id}}" }, "layout": { "top": 10, "leading": 20 } } } ] } } } }
        ] } }
        """, store: store, harness: harness)
        harness.drain(0.4)
        let list = try XCTUnwrap(collection("list", in: harness))
        list.layoutIfNeeded()
        let heights = (0..<2).compactMap { list.layoutAttributesForItem(at: IndexPath(item: $0, section: 0))?.frame.height }
        XCTAssertEqual(heights.count, 2)
        XCTAssertEqual(heights.first ?? 0, 80, accuracy: 0.5)
        XCTAssertEqual(heights.last ?? 0, 80, accuracy: 0.5, "hidden, the view keeps its place")
    }
}
